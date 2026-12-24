# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe MaintenanceRecordBlueprint, type: :model do
  before do
    silence_broadcasts!(:tree_map)
  end

  let(:user) { create(:user, first_name: "Andriy", last_name: "Melnyk") }
  let(:tree) { create(:tree) }
  let(:maintenance_record) do
    create(:maintenance_record, :with_cost, user: user, maintainable: tree,
                                            notes: "Replaced sensor module",
                                            latitude: 49.4285, longitude: 32.0620,
                                            hardware_verified: true)
  end

  describe ":index view" do
    subject(:parsed) { JSON.parse(described_class.render(maintenance_record, view: :index)) }

    it "includes identifier" do
      expect(parsed["id"]).to eq(maintenance_record.id)
    end

    it "includes action_type and timing" do
      expect(parsed["action_type"]).to eq("inspection")
      expect(parsed).to have_key("performed_at")
    end

    it "includes notes" do
      expect(parsed["notes"]).to eq("Replaced sensor module")
    end

    it "includes cost fields" do
      expect(parsed["labor_hours"]).to eq(maintenance_record.labor_hours.to_s)
      expect(parsed["parts_cost"]).to eq(maintenance_record.parts_cost.to_s)
    end

    it "includes hardware_verified flag" do
      expect(parsed["hardware_verified"]).to be true
    end

    it "includes location" do
      expect(parsed["latitude"]).to eq(maintenance_record.latitude.to_s)
      expect(parsed["longitude"]).to eq(maintenance_record.longitude.to_s)
    end

    it "includes computed total_cost" do
      expected_cost = (maintenance_record.labor_hours.to_f * MaintenanceRecord::LABOR_RATE_PER_HOUR) +
                      maintenance_record.parts_cost.to_f
      expect(parsed["total_cost"]).to eq(expected_cost.round(2))
    end

    it "includes computed photo_count" do
      expect(parsed["photo_count"]).to be(0)
    end

    it "includes computed maintainable_label with Tree did" do
      expect(parsed["maintainable_label"]).to eq("Tree // #{tree.did}")
    end

    it "includes the author by name" do
      user_data = parsed["user"]
      expect(user_data).to be_a(Hash)
      expect(user_data["first_name"]).to eq("Andriy")
      expect(user_data["last_name"]).to eq("Melnyk")
      expect(user_data["full_name"]).to eq("Andriy Melnyk")
    end

    it "says nothing about the author beyond the name" do
      expect(parsed["user"].keys).to contain_exactly("id", "first_name", "last_name", "full_name")
    end
  end

  describe ":show view" do
    subject(:parsed) { JSON.parse(described_class.render(maintenance_record, view: :show)) }

    it "inherits all :index fields" do
      expect(parsed["action_type"]).to eq("inspection")
      expect(parsed["notes"]).to eq("Replaced sensor module")
      expect(parsed).to have_key("total_cost")
      expect(parsed).to have_key("photo_count")
      expect(parsed).to have_key("maintainable_label")
      expect(parsed).to have_key("user")
    end

    it "includes photo_urls as an empty array when no photos attached" do
      expect(parsed["photo_urls"]).to eq([])
    end
  end

  # `User#full_name` без імені віддає адресу, а запис читає власник заліза: чужий (адмін платформи, що перемкнувся)
  # їхав би йому поштою і в JSON, хоч сторінка того ж запису пише «Невідомий».
  describe "people without a name" do
    let(:own) { create(:user, organization: tree.cluster.organization, first_name: nil, last_name: nil) }
    let(:outsider) { create(:user, :super_admin, organization: create(:organization), first_name: nil, last_name: nil) }

    def names_in_json(author:, editor:)
      record = create(:maintenance_record, maintainable: tree, user: author, edited_by_ids: [ editor.id ])
      json = described_class.render_as_hash(record, view: :show)
      [ json[:user], *json[:edited_by] ].pluck(:full_name)
    end

    it "gives the e-mail of a colleague and nothing for a stranger, author or editor" do
      expect(names_in_json(author: own, editor: outsider)).to eq([ own.email_address, nil ])
      expect(names_in_json(author: outsider, editor: own)).to eq([ nil, own.email_address ])
    end
  end

  describe "maintainable_label with Gateway" do
    let(:gateway) { create(:gateway, cluster: create(:cluster)) }
    let(:gateway_record) do
      create(:maintenance_record, user: user, maintainable: gateway)
    end

    it "renders Gateway uid in label" do
      parsed = JSON.parse(described_class.render(gateway_record, view: :index))
      expect(parsed["maintainable_label"]).to eq("Gateway // #{gateway.uid}")
    end
  end

  describe "total_cost without cost trait" do
    let(:no_cost_record) do
      create(:maintenance_record, user: user, maintainable: tree)
    end

    # 🔴 [ARCH.103] Суперечність була видна в ОДНОМУ payload'і: обидва доданки
    # чесно віддавались як `null`, а похідний `total_cost` поруч — упевненим `0.0`.
    # Пін тримає саме СПІВСТАВЛЕННЯ трьох полів, а не одне значення: інакше
    # «полагодити» його можна було б, зробивши null і доданки.
    it "reports total_cost as null when its addends are null" do
      parsed = JSON.parse(described_class.render(no_cost_record, view: :index))

      expect(parsed["labor_hours"]).to be_nil
      expect(parsed["parts_cost"]).to be_nil
      expect(parsed["total_cost"]).to be_nil
    end
  end

  describe "collection rendering" do
    let!(:records) do
      create_list(:maintenance_record, 3, user: user, maintainable: tree)
    end

    it "renders an array of maintenance records" do
      parsed = JSON.parse(described_class.render(records, view: :index))
      expect(parsed).to be_an(Array)
      expect(parsed.size).to eq(3)
      expect(parsed).to all(include("total_cost", "maintainable_label"))
    end
  end

  describe "index view with maintainable_label edge cases" do
    it "renders maintainable_label with did for tree" do
      record = create(:maintenance_record, user: user, maintainable: tree)
      json = described_class.render_as_hash(record, view: :index)

      expect(json[:maintainable_label]).to include("Tree")
      expect(json[:maintainable_label]).to include(tree.did)
    end

    it "renders maintainable_label with uid for gateway" do
      gateway = create(:gateway)
      record = create(:maintenance_record, user: user, maintainable: gateway)
      json = described_class.render_as_hash(record, view: :index)

      expect(json[:maintainable_label]).to include("Gateway")
      expect(json[:maintainable_label]).to include(gateway.uid)
    end
  end

  describe "show view photo_urls edge cases" do
    it "renders empty photo_urls when no photos attached" do
      record = create(:maintenance_record, user: user, maintainable: tree)
      json = described_class.render_as_hash(record, view: :show)

      expect(json[:photo_urls]).to eq([])
    end
  end

  describe "maintainable_label when maintainable is nil" do
    it "handles nil maintainable gracefully" do
      record = create(:maintenance_record, user: user, maintainable: tree)
      allow(record).to receive(:maintainable).and_return(nil)
      json = described_class.render_as_hash(record, view: :index)
      expect(json[:maintainable_label]).to include("//")
    end
  end

  describe "maintainable_label when did is nil but uid is present" do
    it "falls back to uid when did method is missing" do
      gateway = create(:gateway)
      gw_record = create(:maintenance_record, user: user, maintainable: gateway)
      json = described_class.render_as_hash(gw_record, view: :index)
      expect(json[:maintainable_label]).to include(gateway.uid)
    end
  end

  describe "show view photo_urls with photos attached" do
    let(:record_with_cost) { create(:maintenance_record, :with_cost, user: user, maintainable: tree) }

    # Доти адреси чекали `url_helpers:` від викликача, а його не передавав ніхто — JSON
    # віддавав порожні рядки під іменами «thumb_url» і «full_url».
    it "points at the photo's own org-scoped address" do
      record_with_cost.photos.attach(
        io: StringIO.new("fake image data for test"),
        filename: "test.jpg",
        content_type: "image/jpeg"
      )
      photo = record_with_cost.photos.first
      json = described_class.render_as_hash(record_with_cost, view: :show)

      expect(json[:photo_urls].first).to include(
        full_url: "/maintenance_records/#{record_with_cost.id}/photos/#{photo.id}",
        thumb_url: "/maintenance_records/#{record_with_cost.id}/photos/#{photo.id}?variant=thumb"
      )
    end
  end
end
