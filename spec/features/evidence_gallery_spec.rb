# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Візит за польовим протоколом — до восьми кадрів: спершу «до», потім «після». Дописує Turbo, не
# ми, тож компонентна спека бачить лише id фреймів, а не те, що перші кадри лишились на екрані.
RSpec.describe "Evidence gallery in a real browser", :js do
  let(:organization) { create(:organization) }
  let(:password)     { "evidence-gallery-pass-1" }
  let(:forester)     { create(:user, :forester, organization: organization, password: password) }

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
  end

  # Відповідь на видалення кладеться у фрейм галереї. Доки за нуля фото його не було, Turbo
  # писав на місці доказів «Content missing».
  it "says there are no photos after the last one is deleted, instead of «Content missing»" do
    open_record_with(1)

    accept_confirm { find("button[aria-label*='frame-0.png']", visible: :all).trigger(:click) }

    expect(page).to have_text(/no photos attached/i)
    expect(page).to have_no_text("Content missing")
    find("a", text: /attach evidence/i).click
    expect(page).to have_field("maintenance_record[photos][]", visible: :all)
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
