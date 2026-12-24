# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Візит за польовим протоколом — до восьми кадрів: спершу «до», потім «після». Дописує Turbo, не
# ми, тож компонентна спека бачить лише id фреймів, а не те, що перші кадри лишились на екрані.
RSpec.describe "Evidence gallery in a real browser", :js do
  let(:organization) { create(:organization) }
  let(:password)     { "evidence-gallery-pass-1" }
  let(:forester)     { create(:user, :forester, organization: organization, password: password) }

  it "adds the remaining photos below the first six" do
    tree = create(:tree, cluster: create(:cluster, organization: organization))
    record = create(:maintenance_record, maintainable: tree, user: forester)
    # Справжнє зображення: сторінка просить мініатюри, і VIPS на підробці віддав би 500.
    image = Vips::Image.black(8, 8, bands: 3).copy(interpretation: :srgb).pngsave_buffer
    record.photos.attach(Array.new(8) do |i|
      { io: StringIO.new(image), filename: "frame-#{i}.png", content_type: "image/png" }
    end)

    sign_in_as(forester, password: password)
    visit_ok "/maintenance_records/#{record.id}"
    expect(page).to have_css("a[href*='/photos/']", count: 6)
    expect(page).to have_text(/8 photos/i)

    # Регістр малює CSS (`uppercase`), тож текст судимо без нього.
    find("a", text: %r{load more // 2 remaining}i).click

    expect(page).to have_css("a[href*='/photos/']", count: 8)
    expect(page).to have_no_css("a", text: /load more/i)
  end
end
