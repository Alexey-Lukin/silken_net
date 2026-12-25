# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Візит за польовим протоколом — до восьми кадрів: спершу «до», потім «після». Дописує Turbo, не
# ми, тож компонентна спека бачить лише id фреймів, а не те, що перші кадри лишились на екрані.
RSpec.describe "Evidence gallery in a real browser", :js do
  let(:organization) { create(:organization) }
  let(:password)     { "evidence-gallery-pass-1" }
  let(:forester)     { create(:user, :forester, organization: organization, password: password) }

  def delete_photo
    accept_confirm { press_delete(0) }
  end

  def press_delete(number) = find("button[aria-label*='frame-#{number}.png']", visible: :all).trigger(:click)

  # Справжнє зображення: сторінка просить мініатюри, і VIPS на підробці віддав би 500.
  def open_record_with(photo_count)
    tree = create(:tree, cluster: create(:cluster, organization: organization))
    record = create(:maintenance_record, maintainable: tree, user: forester)
    image = Vips::Image.black(8, 8, bands: 3).copy(interpretation: :srgb).pngsave_buffer
    record.photos.attach(Array.new(photo_count) do |i|
      { io: StringIO.new(image), filename: "frame-#{i}.png", content_type: "image/png" }
    end)

    sign_in_as(forester, password: password)
    visit_ok "/maintenance_records/#{record.id}"
    record
  end

  # Відповідь на видалення кладеться у фрейм галереї. Доки за нуля фото його не було, Turbo
  # писав на місці доказів «Content missing».
  it "says there are no photos after the last one is deleted, instead of «Content missing»" do
    open_record_with(1)

    delete_photo

    expect(page).to have_text(/no photos attached/i)
    expect(page).to have_no_text("Content missing")
    find("a", text: /attach evidence/i).click
    expect(page).to have_field("maintenance_record[photos][]", visible: :all)
  end

  # Відповідь на «×» міняє лише фрейм галереї, а плашки сторінки стоять поза ним: кадр лишався на місці,
  # кнопка зникала, а причини не було ніде.
  it "says inside the gallery why the photo stayed" do
    record = open_record_with(1)
    record.attest!(create(:user, :forester, organization: organization))

    delete_photo

    expect(page).to have_css("turbo-frame#maintenance_photos_#{record.id}", text: /this record is attested/i)

    page.execute_script("Turbo.visit('/clusters')")
    settle_on("/clusters")
    page.go_back
    expect(page).to have_css("turbo-frame#maintenance_photos_#{record.id}")
    expect(page).to have_no_text(/this record is attested/i)
  end

  it "shows the login page, not «Content missing», once the session is gone" do
    open_record_with(1)
    forester.update!(password: "evidence-gallery-pass-2")

    delete_photo

    expect(page).to have_css("input[type=password]")
    expect(page).to have_no_text("Content missing")
  end

  # 🔴 Запит не дійшов — Turbo лише пише в консоль і знову вмикає кнопку, тож людина або йшла, вважаючи дію
  # виконаною, або тиснула наосліп.
  it "says when a press never reached the server, and takes it back once one does" do
    open_record_with(1)

    offline do
      delete_photo
      expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
    end
    delete_photo

    expect(page).to have_text(/photo removed/i)
    expect(page).to have_no_css("#flash_assertive", text: /connection was lost/i)
  end

  # Фрейм теж тримає одну форму: другий «×» скасовував перше видалення. Сторінка тут лишається, тож і слово лишається на
  # ній — за людиною, яка пішла далі, воно не їде.
  it "does not let a second delete cancel the first one, and says so" do
    record = open_record_with(2)
    page.execute_script("window.confirm = () => true")
    hold_next_form

    2.times { |number| press_delete(number) }
    release_form

    expect(page).to have_text(/photo removed/i)
    expect(record.reload.photos.map { |photo| photo.filename.to_s }).to eq([ "frame-1.png" ])
    expect(page).to have_css("#flash_assertive", text: /not accepted/i)

    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")
    expect(page).to have_no_css("#flash_assertive > div")
  end

  # Людина пішла, а перше видалення ще летить: повторювати тут нічого, тож і слово лишається позаду.
  it "does not take that word along when the person leaves before the first delete is done" do
    open_record_with(2)
    page.execute_script("window.confirm = () => true")
    hold_next_form
    2.times { |number| press_delete(number) }
    expect(page).to have_css("#flash_assertive", text: /not accepted/i)

    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")

    expect(page).to have_no_css("#flash_assertive > div")
  end

  # Кадр ще видаляється, а людина вже на тривогах. Та форма тут нікому не заважає: список живий, тривогу можна закрити. А її
  # запізніла відповідь — не кінець тієї, що летить зараз: доти друга тривога після неї знову мовчки скасовувала першу.
  it "leaves the next page alone while the photo is still being deleted", :aggregate_failures do
    record = open_record_with(1)
    page.execute_script("window.confirm = () => true")
    hold_next_form
    press_delete(0)
    first, second = create_list(:ews_alert, 2, cluster: create(:cluster, organization: organization), tree: nil)
    row, next_row = [ first, second ].map { |alert| "#ews_alert_#{alert.id}" }
    find("#sidebar-navigation a[href='/alerts']").click
    settle_on("/alerts")
    fresh = create(:ews_alert, cluster: first.cluster, tree: nil)
    page.execute_script(%q(Turbo.renderStreamMessage('<turbo-stream action="refresh"></turbo-stream>')))
    expect(page).to have_css("#ews_alert_#{fresh.id}")

    hold_next_form
    within(row) { click_button(type: "submit") }
    await_answer { release_form }
    within(next_row) { click_button(type: "submit") }
    release_form

    expect(page).to have_no_css("#{row} button")
    expect(page).to have_css("#flash_assertive", text: /not accepted/i)
    expect([ first, second ].map { |alert| alert.reload.status }).to eq(%w[resolved active])
    expect(record.reload.photos).to be_empty
  end

  # Форми фрейму перехід не скасовує, тож знімок сторінки памʼятає її як таку, що летить. Запит відтоді пропав, а після
  # «Назад» стара мітка спиняла б кожну кнопку.
  it "still deletes after Back, though the page was left with a delete that never arrived" do
    record = open_record_with(2)
    page.execute_script("window.confirm = () => true")
    hold_next_form
    press_delete(0)
    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")
    offline do
      release_form
      expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
    end

    page.go_back
    settle_on("/maintenance_records/#{record.id}")
    press_delete(1)

    expect(page).to have_text(/photo removed/i)
    expect(record.reload.photos.sole.filename.to_s).to eq("frame-0.png")
  end

  # Пальцем наводити нічим: хрестик лишався невидимим, але дотик приймав — людина торкалась кута фото, щоб його
  # відкрити, а діставала «видалити?».
  it "shows the delete button and the file name on a touch screen, where nothing hovers" do
    page.driver.browser.page.command("Emulation.setTouchEmulationEnabled", enabled: true)
    open_record_with(1)

    expect(page).to have_css("button[aria-label*='frame-0.png']")
    expect(page).to have_css("p", text: "frame-0.png")
  end

  it "adds the remaining photos below the first six" do
    open_record_with(8)
    expect(page).to have_css("a[href*='/photos/']", count: 6)
    expect(page).to have_text(/8 photos/i)

    # Регістр малює CSS (`uppercase`), тож текст судимо без нього.
    find("a", text: %r{load more // 2 remaining}i).click

    expect(page).to have_css("a[href*='/photos/']", count: 8)
    expect(page).to have_no_css("a", text: /load more/i)
  end
end
