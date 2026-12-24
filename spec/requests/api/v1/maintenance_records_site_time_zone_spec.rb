# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# ⚖️ [SEC.37, founder 2026-10-25] Момент візиту, вписаний рукою без зони, читається в зоні
# ДІЛЯНКИ цілі. Зону цих прикладів обрано так, щоб стара поведінка (UTC-парсинг) падала:
# «14:00» у Токіо (+9) — уже минуле, а прочитане як UTC — ще майбутнє, і валідація «не в
# майбутньому» відкидає запис. Пін зсуває зону ЗАСТОСУНКУ, не процесу (скіл `backend` #31).
RSpec.describe "Maintenance record — site time zone [SEC.37]", type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:forester) { create(:user, :forester, organization: organization) }
  let(:headers) { { "Authorization" => "Bearer #{forester.generate_token_for(:api_access)}" } }
  let(:cluster) { create(:cluster, organization: organization, time_zone: "Asia/Tokyo") }
  let(:tree) { create(:tree, cluster: cluster) }

  before do
    silence_broadcasts!(:tree_map)
    allow(EcosystemHealingWorker).to receive(:perform_async)
  end

  def create_record(performed_at, target: tree)
    post "/maintenance_records",
         params: { maintenance_record: {
           maintainable_type: "Tree", maintainable_id: target.id, action_type: "inspection",
           performed_at: performed_at, notes: "Routine inspection of the node completed."
         } },
         headers: idempotent(headers), as: :json
  end

  it "reads a zone-less moment in the zone of the target's site" do
    travel_to(Time.utc(2026, 5, 23, 12, 0, 0)) do
      create_record("2026-05-23T14:00")

      expect(response).to have_http_status(:created)
      expect(MaintenanceRecord.last.performed_at).to eq(Time.utc(2026, 5, 23, 5, 0, 0))
    end
  end

  # Виміряний дефект із подання: о 16:30 за Києвом лісник вписує київські 14:00 — доти сервер
  # читав їх як 14:00 UTC, тобто як майбутнє, і відкидав запис «≤ 13:30».
  it "accepts Kyiv 14:00 entered at Kyiv 16:30 as 11:00 UTC" do
    cluster.update!(time_zone: "Europe/Kyiv")

    travel_to(Time.utc(2026, 10, 24, 13, 30, 0)) do
      create_record("2026-10-24T14:00")

      expect(response).to have_http_status(:created)
      expect(MaintenanceRecord.last.performed_at).to eq(Time.utc(2026, 10, 24, 11, 0, 0))
    end
  end

  it "keeps a moment with an explicit offset absolute, whatever the site zone" do
    travel_to(Time.utc(2026, 5, 23, 12, 0, 0)) do
      create_record("2026-05-23T10:00:00Z")

      expect(MaintenanceRecord.last.performed_at).to eq(Time.utc(2026, 5, 23, 10, 0, 0))
    end
  end

  it "re-reads an edited moment in the site zone too" do
    record = create(:maintenance_record, user: forester, maintainable: tree,
                                         performed_at: Time.utc(2026, 5, 20, 3, 0, 0))

    travel_to(Time.utc(2026, 5, 23, 12, 0, 0)) do
      patch "/maintenance_records/#{record.id}",
            params: { maintenance_record: { performed_at: "2026-05-22T09:00" } },
            headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(record.reload.performed_at).to eq(Time.utc(2026, 5, 22, 0, 0, 0))
    end
  end

  # Форма друкує момент без секунд у зоні СТАРОЇ цілі; ті самі цифри назад — момент не
  # перечитується, інакше повторне збереження різало б секунди, а зміна цілі зсувала б момент.
  it "keeps the absolute moment when an edit returns the digits the form printed" do
    record = create(:maintenance_record, user: forester, maintainable: tree,
                                         performed_at: Time.utc(2026, 5, 20, 3, 0, 37))

    patch "/maintenance_records/#{record.id}",
          params: { maintenance_record: { performed_at: "2026-05-20T12:00",
                                          notes: "Re-checked the anchor collar and the seal." } },
          headers: headers, as: :json

    expect(record.reload.performed_at).to eq(Time.utc(2026, 5, 20, 3, 0, 37))
  end

  it "does not re-read unchanged digits in the zone of a newly chosen target" do
    kyiv_tree = create(:tree, cluster: create(:cluster, organization: organization, time_zone: "Europe/Kyiv"))
    record = create(:maintenance_record, user: forester, maintainable: tree,
                                         performed_at: Time.utc(2026, 5, 20, 3, 0, 0))

    patch "/maintenance_records/#{record.id}",
          params: { maintenance_record: { maintainable_id: kyiv_tree.id, performed_at: "2026-05-20T12:00" } },
          headers: headers, as: :json

    expect(response).to have_http_status(:ok)
    expect(record.reload.performed_at).to eq(Time.utc(2026, 5, 20, 3, 0, 0))
  end

  it "leaves the moment alone when an edit does not send it" do
    record = create(:maintenance_record, user: forester, maintainable: tree,
                                         performed_at: Time.utc(2026, 5, 20, 3, 0, 0))

    patch "/maintenance_records/#{record.id}",
          params: { maintenance_record: { notes: "Re-checked the anchor collar and the seal." } },
          headers: headers, as: :json

    expect(record.reload.performed_at).to eq(Time.utc(2026, 5, 20, 3, 0, 0))
  end

  # Одрук у номері цілі повертає форму. Лісник виправляє номер, часу не чіпає, а сервер читає цифри поля
  # в зоні ділянки, — тож форма мусить віддати рівно ті, які дістала: надруковані в UTC рухали б візит.
  describe "an edit returned by the form" do
    let(:record) do
      create(:maintenance_record, user: forester, maintainable: tree, performed_at: Time.utc(2026, 5, 20, 3, 0, 37))
    end

    def edit(target, performed_at)
      patch "/maintenance_records/#{record.id}", headers: headers.merge("Accept" => "text/html"),
                                                 params: { maintenance_record: { **target, performed_at: performed_at } }
      Nokogiri::HTML5(response.body)
    end

    def returned_digits(page) = page.at_css("input[name='maintenance_record[performed_at]']")["value"]

    { "a number nobody has" => ->(tree) { { maintainable_id: tree.id + 1_000 } },
      "a blank number" => ->(_tree) { { maintainable_id: "" } },
      "a gateway under the tree's number" => ->(tree) { { maintainable_type: "Gateway", maintainable_id: tree.id } }
    }.each do |name, typo|
      it "keeps the moment through #{name} and the corrected edit" do
        page = edit(typo.call(tree), "2026-05-20T12:00")

        expect(response).to have_http_status(:unprocessable_content)
        expect(returned_digits(page)).to eq("2026-05-20T12:00")
        expect(page.text).to include("Asia/Tokyo")

        edit({ maintainable_type: "Tree", maintainable_id: tree.id }, returned_digits(page))
        expect(record.reload.performed_at).to eq(Time.utc(2026, 5, 20, 3, 0, 37))
      end
    end

    it "does not answer a cleared time with the current moment" do
      page = edit({ maintainable_id: tree.id }, "")

      expect(response).to have_http_status(:unprocessable_content)
      expect(returned_digits(page)).to be_blank
    end

    # Дзеркало: цифри, які людина змінила, читаються й друкуються в тій самій зоні.
    it "returns changed digits as typed, too" do
      digits = returned_digits(edit({ maintainable_id: tree.id + 1_000 }, "2026-05-20T11:00"))
      expect(digits).to eq("2026-05-20T11:00")

      edit({ maintainable_id: tree.id }, digits)
      expect(record.reload.performed_at).to eq(Time.utc(2026, 5, 20, 2, 0, 0))
    end
  end

  # Візит щойно, за годинником ділянки. Без відомої цілі зони немає, і ті самі цифри, прочитані як UTC, —
  # майбутнє: форма радила б зіпсувати правильний час, а хибний номер лишала б непозначеним.
  describe "a new record rejected by the form" do
    before { sign_in_via_form(forester, password: "password12345") }

    def submit(target_id, performed_at)
      post "/maintenance_records", headers: { "Accept" => "text/html" }, params: {
        maintenance_record: { maintainable_type: "Tree", maintainable_id: target_id, action_type: "inspection",
                              performed_at: performed_at, notes: "Routine inspection of the node completed." }
      }
      expect(response).to have_http_status(:unprocessable_content)
      Nokogiri::HTML5(response.body)
    end

    def marked_fields(page) = page.css("[aria-invalid='true']").map { |field| field["name"] }

    it "marks the unknown target and leaves the correct time alone" do
      travel_to(Time.utc(2026, 5, 23, 12, 5, 0)) do
        page = submit(tree.id + 1_000, "2026-05-23T21:00")

        expect(marked_fields(page)).to eq([ "maintenance_record[maintainable_id]" ])
        reason = page.at_css("##{page.at_css("[aria-invalid='true']")['aria-describedby']}").text
        expect(reason).to include("no such number")
      end
    end

    # «Зараз» — підказка щойно відкритій формі. У відхиленій воно ставало б часом візиту вже за другим
    # натисканням: лісник бачить заповнене поле й подає вечірню мить замість ранкової роботи.
    it "leaves a forgotten time empty instead of filling in the moment of the second press" do
      page = submit(tree.id, "")

      expect(marked_fields(page)).to eq([ "maintenance_record[performed_at]" ])
      expect(page.at_css("input[name='maintenance_record[performed_at]']")["value"]).to be_blank
    end

    it "still refuses a future visit, and prints the limit by the clock of the site" do
      travel_to(Time.utc(2026, 5, 23, 12, 5, 0)) do
        page = submit(tree.id, "2026-05-23T21:30")

        expect(marked_fields(page)).to eq([ "maintenance_record[performed_at]" ])
        expect(page.css("[role='alert']").text).to include("2026-05-23 21:05:00 +0900")
      end
    end
  end

  # Межа-день — доба ДІЛЯНКИ запису, як і час, що сторінка друкує: доти дата ставала північчю UTC, тож
  # `from=to=<день>` віддавав порожнечу, а будь-який діапазон мовчки губив останній день.
  describe "a day-only journal filter" do
    let(:kyiv_tree) do
      create(:tree, cluster: create(:cluster, organization: organization, time_zone: "Europe/Kyiv"))
    end

    def visit_at(target, moment)
      create(:maintenance_record, user: forester, maintainable: target, performed_at: moment).id
    end

    def ids_for(filter)
      get "/maintenance_records", params: filter, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      response.parsed_body["data"].map { |r| r["id"] }
    end

    # Токіо +9, Київ улітку +3: ті самі 23 травня починаються й кінчаються в різні миті.
    it "returns the whole day of each record's own site" do
      inside = [ visit_at(tree, Time.utc(2026, 5, 22, 15, 30)), visit_at(tree, Time.utc(2026, 5, 23, 14, 30)),
                 visit_at(kyiv_tree, Time.utc(2026, 5, 22, 21, 30)), visit_at(kyiv_tree, Time.utc(2026, 5, 23, 20, 30)) ]
      visit_at(tree, Time.utc(2026, 5, 22, 14, 30))
      visit_at(tree, Time.utc(2026, 5, 23, 15, 30))
      visit_at(kyiv_tree, Time.utc(2026, 5, 22, 20, 30))
      visit_at(kyiv_tree, Time.utc(2026, 5, 23, 21, 30))

      expect(ids_for(from: "2026-05-23", to: "2026-05-23")).to match_array(inside)
    end

    it "covers gateways and combines with the other filters" do
      gateway = create(:gateway, cluster: cluster)
      visit = visit_at(gateway, Time.utc(2026, 5, 23, 14, 30))
      visit_at(tree, Time.utc(2026, 5, 23, 14, 30))

      expect(ids_for(to: "2026-05-23", maintainable_type: "Gateway", maintainable_id: gateway.id)).to eq([ visit ])
    end

    it "keeps a bound with a time exact" do
      visit = visit_at(tree, Time.utc(2026, 5, 23, 10, 0))
      visit_at(tree, Time.utc(2026, 5, 23, 10, 1))

      expect(ids_for(to: "2026-05-23T10:00:00Z")).to eq([ visit ])
    end

    it "answers an organization without a site with an empty journal" do
      Cluster.where(organization: organization).delete_all

      expect(ids_for(to: "2026-05-23")).to be_empty
    end
  end

  describe "the new-record form" do
    let(:html_headers) { headers.merge("Accept" => "text/html") }

    it "names the site zone of its own target and prefills its local now" do
      travel_to(Time.utc(2026, 5, 23, 12, 0, 0)) do
        get "/maintenance_records/new", params: { maintainable_type: "Tree", maintainable_id: tree.id },
                                        headers: html_headers

        expect(response.body).to include("Asia/Tokyo")
        expect(response.body).to include('value="2026-05-23T21:00"')
      end
    end

    # Префіл бере ціль із параметрів без гарда — зона чужої ділянки не друкується, і «зараз»
    # не підставляється: це було б і оракулом, і тихим зсувом.
    it "does not print the zone of a foreign target" do
      foreign = create(:tree, cluster: create(:cluster, organization: other_organization,
                                                        time_zone: "America/Manaus"))

      get "/maintenance_records/new", params: { maintainable_type: "Tree", maintainable_id: foreign.id },
                                      headers: html_headers

      expect(response.body).not_to include("America/Manaus")
      expect(response.body).to include(ERB::Util.html_escape(I18n.t("maintenance.form.performed_at_zone_unknown")))
    end

    # Тип звіряється ДО `record.maintainable`: інакше названий клієнтом клас став би оракулом
    # існування рядка в будь-якій таблиці (SEC.36-B) — тут це був би ще й 500 на `cluster_id`.
    it "does not resolve a target of a type outside the allowlist" do
      get "/maintenance_records/new", params: { maintainable_type: "User", maintainable_id: forester.id },
                                      headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(ERB::Util.html_escape(I18n.t("maintenance.form.performed_at_zone_unknown")))
    end
  end
end
