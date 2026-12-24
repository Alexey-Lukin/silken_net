# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe MaintenanceRecord, type: :model do
  before do
    allow(EcosystemHealingWorker).to receive(:perform_async)
  end

  # =========================================================================
  # ASSOCIATIONS
  # =========================================================================
  describe "associations" do
    it "belongs to user" do
      assoc = described_class.reflect_on_association(:user)
      expect(assoc.macro).to eq(:belongs_to)
    end

    it "belongs to maintainable (polymorphic)" do
      assoc = described_class.reflect_on_association(:maintainable)
      expect(assoc.macro).to eq(:belongs_to)
      expect(assoc.options[:polymorphic]).to be true
    end

    it "belongs to ews_alert (optional)" do
      assoc = described_class.reflect_on_association(:ews_alert)
      expect(assoc.macro).to eq(:belongs_to)
      expect(assoc.options[:optional]).to be true
    end

    it "has many attached photos" do
      expect(described_class.new).to respond_to(:photos)
    end
  end

  # =========================================================================
  # ENUMS
  # =========================================================================
  describe "enums" do
    it "defines all action_type values with prefix" do
      record = build(:maintenance_record)
      expect(record).to respond_to(:action_type_installation?)
      expect(record).to respond_to(:action_type_inspection?)
      expect(record).to respond_to(:action_type_cleaning?)
      expect(record).to respond_to(:action_type_repair?)
      expect(record).to respond_to(:action_type_decommissioning?)
      expect(record).to respond_to(:action_type_biomass_extraction?)
    end
  end

  # =========================================================================
  # VALIDATIONS — базові
  # =========================================================================
  # [SEC.27] Найстаріше вкладення дерева і єдине, чия валідація роками не мала
  # поведінкового піна: `spec/quality/attachment_validation_discipline_spec.rb`
  # стереже, що декларація ІСНУЄ, і структурно сліпий до того, чи вона працює.
  # Тут — доказова база Evidence Protocol, тож пара «проходить ⊥ відпадає»
  # коштує дешевше за будь-який інший пін цієї родини.
  describe "photos attachment validation" do
    let(:record) { create(:maintenance_record) }

    def attach_photo(content_type:, bytes: "x")
      record.photos.attach(
        io: StringIO.new(bytes), filename: "evidence", content_type: content_type
      )
    end

    it "accepts the field-photo formats a phone produces" do
      attach_photo(content_type: "image/heic")
      expect(record).to be_valid
    end

    it "rejects a content type outside the allow-list" do
      attach_photo(content_type: "application/pdf")
      expect(record).not_to be_valid
      expect(record.errors[:photos]).to be_present
    end

    it "rejects a photo over the size ceiling" do
      attach_photo(content_type: "image/jpeg", bytes: "x" * 21.megabytes)
      expect(record).not_to be_valid
    end

    # Памʼять телефона повна або кадр ще в хмарі — файл на нуль байтів. Із назвою .jpg він виконував вимогу
    # фото для ремонту, а замок доказу не давав прибрати порожнечу.
    it "does not take an empty file for a photo" do
      repair = build(:maintenance_record, :repair,
                     photos: [ { io: StringIO.new(""), filename: "evidence.jpg", content_type: "image/jpeg" } ])

      expect(repair).not_to be_valid
      expect(repair.errors).to be_of_kind(:photos, :file_size_not_between)
      I18n.available_locales.each do |locale|
        message = I18n.with_locale(locale) { repair.tap(&:valid?).errors[:photos].join }
        expect(message).not_to include("Translation missing"), locale.to_s
      end
    end

    it "caps the number of photos per record" do
      11.times { attach_photo(content_type: "image/jpeg") }
      expect(record).not_to be_valid
      expect(record.errors[:photos]).to be_present
    end
  end

  describe "validations" do
    it "is valid with default factory" do
      expect(build(:maintenance_record)).to be_valid
    end

    it "requires action_type" do
      expect(build(:maintenance_record, action_type: nil)).not_to be_valid
    end

    # Порівняння з межами саме додає «порожнє»: біля поля стояло б те саме речення двічі.
    it "requires performed_at, and says so once" do
      record = build(:maintenance_record, performed_at: nil)

      expect(record).not_to be_valid
      expect(record.errors[:performed_at]).to eq([ "can't be blank" ])
    end

    it "requires notes" do
      expect(build(:maintenance_record, notes: nil)).not_to be_valid
    end

    it "requires notes to be at least 10 characters" do
      expect(build(:maintenance_record, notes: "Short")).not_to be_valid
    end

    # Рік двома цифрами: `datetime-local` віддає 0026, а журнал друкує той самий «24.12.26».
    it "rejects a year typed with two digits" do
      record = build(:maintenance_record, performed_at: Time.utc(26, 12, 24, 12))

      expect(record).not_to be_valid
      expect(record.errors).to be_of_kind(:performed_at, :greater_than_or_equal_to)
    end

    # Дерево поза ділянкою зони не має, але «майбутнє» судять і в нього.
    it "rejects performed_at in the future, on a tree outside any site too" do
      expect(build(:maintenance_record, performed_at: 1.hour.from_now)).not_to be_valid
      expect(build(:maintenance_record, maintainable: create(:tree, cluster: nil), performed_at: 1.hour.from_now))
        .not_to be_valid
    end

    # -----------------------------------------------------------------------
    # OpEx Financial Tracking
    # -----------------------------------------------------------------------
    describe "labor_hours" do
      it "allows nil" do
        expect(build(:maintenance_record, labor_hours: nil)).to be_valid
      end

      it "allows zero" do
        expect(build(:maintenance_record, labor_hours: 0)).to be_valid
      end

      it "allows positive value" do
        expect(build(:maintenance_record, labor_hours: 3.5)).to be_valid
      end

      it "rejects negative value" do
        record = build(:maintenance_record, labor_hours: -1)
        expect(record).not_to be_valid
        expect(record.errors[:labor_hours]).to be_present
      end
    end

    describe "parts_cost" do
      it "allows nil" do
        expect(build(:maintenance_record, parts_cost: nil)).to be_valid
      end

      it "allows zero" do
        expect(build(:maintenance_record, parts_cost: 0)).to be_valid
      end

      it "allows positive value" do
        expect(build(:maintenance_record, parts_cost: 250.50)).to be_valid
      end

      it "rejects negative value" do
        record = build(:maintenance_record, parts_cost: -10)
        expect(record).not_to be_valid
        expect(record.errors[:parts_cost]).to be_present
      end
    end

    # Стеля числа — розмір колонки. Понад неї база відмовляла вже після вантаження фото, і замість помилки
    # біля поля лісник бачив 500. Друге число переповнює її лише після округлення.
    { labor_hours: [ 999_999.99, 999_999.996 ], parts_cost: [ 99_999_999.99, 99_999_999.996 ],
      biomass_yield_kg: [ 99_999_999.99, 99_999_999.996 ] }.each do |field, (largest, too_large)|
      it "keeps #{field} within its column, whatever the action type" do
        record = create(:maintenance_record, field => largest)

        expect(record.update(field => too_large)).to be false
        expect(record.errors).to be_of_kind(field, :less_than)
      end
    end

    # -----------------------------------------------------------------------
    # Hardware State Sync
    # -----------------------------------------------------------------------
    describe "hardware_verified" do
      it "defaults to false" do
        expect(described_class.new.hardware_verified).to be false
      end

      it "accepts true" do
        expect(build(:maintenance_record, :hardware_verified)).to be_valid
      end
    end

    # -----------------------------------------------------------------------
    # Afterlife Economy: biomass_yield_kg
    # -----------------------------------------------------------------------
    describe "biomass_yield_kg" do
      it "is required for biomass_extraction" do
        record = build(:maintenance_record, action_type: :biomass_extraction,
                       notes: "Extracted dead wood for Biochar.",
                       biomass_yield_kg: nil)
        expect(record).not_to be_valid
        expect(record.errors[:biomass_yield_kg]).to be_present
      end

      it "must be greater than 0 for biomass_extraction" do
        record = build(:maintenance_record, action_type: :biomass_extraction,
                       notes: "Extracted dead wood for Biochar.",
                       biomass_yield_kg: 0)
        expect(record).not_to be_valid
        expect(record.errors[:biomass_yield_kg]).to be_present
      end

      it "accepts positive value for biomass_extraction" do
        expect(build(:maintenance_record, :biomass_extraction, :with_evidence)).to be_valid
      end

      it "does not require biomass_yield_kg for other action types" do
        expect(build(:maintenance_record, action_type: :inspection, biomass_yield_kg: nil)).to be_valid
      end
    end

    # -----------------------------------------------------------------------
    # GPS Coordinates (anti-sofa-repair)
    # -----------------------------------------------------------------------
    describe "coordinates" do
      it "allows nil latitude and longitude" do
        expect(build(:maintenance_record, latitude: nil, longitude: nil)).to be_valid
      end

      it "is valid with GPS coordinates" do
        expect(build(:maintenance_record, :with_gps)).to be_valid
      end

      it "rejects latitude out of range" do
        record = build(:maintenance_record, latitude: 100.0, longitude: 32.0)
        expect(record).not_to be_valid
        expect(record.errors[:latitude]).to be_present
      end

      it "rejects longitude out of range" do
        record = build(:maintenance_record, latitude: 49.0, longitude: 200.0)
        expect(record).not_to be_valid
        expect(record.errors[:longitude]).to be_present
      end
    end

    # -----------------------------------------------------------------------
    # Evidence Protocol (Trust Protocol)
    # -----------------------------------------------------------------------
    describe "photos required for repair and installation" do
      it "is invalid for :repair without photos" do
        record = build(:maintenance_record, :repair)
        expect(record).not_to be_valid
        expect(record.errors[:photos]).to include(
          a_string_matching(/required for 'repair' and 'installation'/)
        )
      end

      it "is invalid for :installation without photos" do
        record = build(:maintenance_record, :installation)
        expect(record).not_to be_valid
        expect(record.errors[:photos]).to include(
          a_string_matching(/required for 'repair' and 'installation'/)
        )
      end

      it "does NOT require photos for :inspection" do
        expect(build(:maintenance_record, action_type: :inspection)).to be_valid
      end

      it "does NOT require photos for :cleaning" do
        expect(build(:maintenance_record, action_type: :cleaning)).to be_valid
      end

      it "does NOT require photos for :decommissioning" do
        expect(build(:maintenance_record, action_type: :decommissioning)).to be_valid
      end

      # 🔴 [E.20, ⚖️ founder 2026-08-24] Пін ПЕРЕВЕРНУТО: доти цей приклад стверджував,
      # що biomass фото НЕ вимагає, і саме на цьому трималась заявка-самозвіт. Тепер
      # доказ вимагається від дверей — підпис під заявкою на вилучення біомаси
      # незворотно оголошує дерево загиблим.
      it "DOES require a photo for :biomass_extraction (its attestation declares the tree dead)" do
        record = build(:maintenance_record, :biomass_extraction)

        expect(record).not_to be_valid
        expect(record.errors[:photos]).to be_present
        expect(build(:maintenance_record, :biomass_extraction, :with_evidence)).to be_valid
      end

      # 🔴 Другі двері, і саме вони визначили ФОРМУ гейта: `on: :create` лишав би
      # обхід «створити як inspection → перевести в biomass».
      # ⚠️ Цей коментар доти обґрунтовував модельне розміщення піна тим, що через
      # HTTP переведення падає РАНІШЕ — на `biomass_yield_kg`, якого немає в
      # permit-списку. Ця підстава померла разом із додаванням писача (E.20,
      # 2026-08-25): поле пермітиться, тож HTTP-двері реальні. Пін лишається тут
      # (модель — дім інваріанта), а дзеркальний request-приклад стереже, що
      # двері закриті САМЕ на цій валідації, а не збігом іншої.
      it "refuses a photo-less record being FLIPPED into :biomass_extraction" do
        record = create(:maintenance_record, action_type: :inspection)

        expect(record.update(action_type: :biomass_extraction, biomass_yield_kg: 42.0)).to be false
        expect(record.errors[:photos]).to be_present
        expect(record.reload.action_type).to eq("inspection")
      end

      # ⛔ Дзеркало сусіда з ПРОТИЛЕЖНИМ знаком: `system_generated` звільняє від
      # Evidence Protocol (у платформи немає камери) — і саме тому платформа НЕ МОЖЕ
      # подати заявку, що виходить у зовнішній реєстр. Скопійований сюди виняток був
      # би дірою з виглядом однорідності.
      it "refuses a biomass claim even from a system-generated record (the platform has no camera)" do
        record = build(:maintenance_record, :biomass_extraction, system_generated: true)

        expect(record).not_to be_valid
        expect(record.errors[:photos]).to be_present
      end

      # Дзеркало: пізніші системні `update` (як `verify`) типу не міняють,
      # тож валідація на них мовчить.
      it "stays silent on later updates that do not touch action_type" do
        record = create(:maintenance_record, :biomass_extraction, :with_evidence)
        record.photos.purge

        expect(record.reload.update(hardware_verified: true)).to be true
      end

      # [ARCH.91] Виняток мусить пережити reload: валідація біжить на кожен
      # `save`, тож ознака, що живе лише в інстансі, робить системний запис
      # невиправно невалідним — і `verify` разом з нею.
      context "when the record is system-generated" do
        it "does NOT require photos" do
          expect(build(:maintenance_record, :installation, system_generated: true)).to be_valid
        end

        it "stays updatable after crossing the persistence boundary" do
          record = create(:maintenance_record, :installation, system_generated: true)

          reloaded = described_class.find(record.id)
          expect(reloaded.system_generated).to be true
          expect(reloaded).to be_valid
          expect(reloaded.update(hardware_verified: true)).to be true
          expect(described_class.find(record.id).update(notes: "Corrected installation note")).to be true
        end

        # Виняток каже «у платформи немає камери» — а тип міняє вже людина.
        it "stops exempting the record once a person turns it into a repair" do
          record = create(:maintenance_record, :installation, system_generated: true)

          expect(described_class.find(record.id).update(action_type: :repair)).to be false
          expect(described_class.find(record.id).tap { |r| r.update(action_type: :repair) }.errors[:photos]).to be_present
        end

        # «Платформа змонтувала» сказано про той вузол, який вона провізіонувала, а не про сусіда.
        it "stops exempting it once a person points it at another tree" do
          record = create(:maintenance_record, :installation, system_generated: true)

          expect(record.update(maintainable: create(:tree))).to be false
          expect(record.errors[:photos]).to be_present
        end

        # Замок питає про фото, яке ВЖЕ є: додане людиною до монтажу платформи — такий самий доказ.
        it "locks a photo attached to it" do
          expect(create(:maintenance_record, :installation, :with_evidence, system_generated: true)).to be_evidence_locked
        end
      end
    end
  end

  # =========================================================================
  # SCOPES
  # =========================================================================
  describe "scopes" do
    describe ".recent" do
      it "orders by performed_at descending" do
        old_record = create(:maintenance_record, performed_at: 2.days.ago)
        new_record = create(:maintenance_record, performed_at: 1.hour.ago)

        expect(described_class.recent.first).to eq(new_record)
        expect(described_class.recent.last).to eq(old_record)
      end
    end

    describe ".by_type" do
      it "filters by action_type" do
        inspection     = create(:maintenance_record, performed_at: 3.hours.ago)
        cleaning_record = create(:maintenance_record, action_type: :cleaning,
                                                      notes: "Cleaned solar panels on node carefully.")

        expect(described_class.by_type(:inspection)).to include(inspection)
        expect(described_class.by_type(:cleaning)).to include(cleaning_record)
        expect(described_class.by_type(:inspection)).not_to include(cleaning_record)
      end
    end

    describe ".hardware_verified" do
      it "returns only hardware_verified records" do
        verified   = create(:maintenance_record, :hardware_verified)
        unverified = create(:maintenance_record, hardware_verified: false)

        results = described_class.hardware_verified
        expect(results).to include(verified)
        expect(results).not_to include(unverified)
      end
    end

    describe ".with_gps" do
      it "returns only records with GPS coordinates" do
        with_gps    = create(:maintenance_record, :with_gps)
        without_gps = create(:maintenance_record)

        expect(described_class.with_gps).to include(with_gps)
        expect(described_class.with_gps).not_to include(without_gps)
      end

      # 🔦 Дзеркало ліхтаря з `tree_spec` — обидві фікстури вище мають або
      # обидві координати, або жодної, тож зламану (АБО-) форму скоупа вони
      # пропускають. Тут це не гігієна: `with_gps` — доказова поверхня
      # Anti-Sofa-Repair, і «є GPS» з однією координатою є хибним свідченням.
      it "excludes a record that has only one coordinate" do
        half_lat = create(:maintenance_record, latitude: 49.4, longitude: nil)
        half_lng = create(:maintenance_record, latitude: nil, longitude: 32.0)

        expect(described_class.with_gps).not_to include(half_lat)
        expect(described_class.with_gps).not_to include(half_lng)
      end
    end
  end

  # =========================================================================
  # METHODS
  # =========================================================================
  # 🔴 [ARCH.103] Три приклади цього блоку доти ЦЕМЕНТУВАЛИ фабрикацію, і два з них
  # зізнавались у власній назві («returns 0.0 when … are nil», «returns only
  # parts_cost when labor_hours is nil»). Тобто сюїта вимагала, щоб «не введено»
  # рахувалось нулем — і поки вона цього вимагала, дефект був не багом, а контрактом.
  describe "#total_cost" do
    it "is nil when neither cost input was entered" do
      record = build(:maintenance_record, labor_hours: nil, parts_cost: nil)
      expect(record.total_cost).to be_nil
    end

    # ⚠️ Пара несуча саме РАЗОМ: перший приклад доводить, що порожнє поле не стає
    # нулем, другий — що ВВЕДЕНИЙ нуль лишається виміром. Без другого найдешевший
    # спосіб «полагодити» перший — глушити будь-який нуль, і тоді безкоштовний
    # візит став би невидимим.
    it "is nil when only one input was entered — a Total may not hide an unknown addend" do
      record = build(:maintenance_record, labor_hours: 2.0, parts_cost: nil)
      expect(record.total_cost).to be_nil

      record = build(:maintenance_record, labor_hours: nil, parts_cost: 150.0)
      expect(record.total_cost).to be_nil
    end

    it "is a real 0.0 when both inputs were entered as zero (a free visit is a measurement)" do
      record = build(:maintenance_record, labor_hours: 0, parts_cost: 0)
      expect(record.total_cost).to eq(0.0)
    end

    it "adds parts_cost to labor cost" do
      record = build(:maintenance_record, labor_hours: 1.0, parts_cost: 300.0)
      expected = (1.0 * MaintenanceRecord::LABOR_RATE_PER_HOUR) + 300.0
      expect(record.total_cost).to eq(expected)
    end
  end

  # =========================================================================
  # CALLBACKS
  # =========================================================================
  describe "callbacks" do
    it "triggers EcosystemHealingWorker after create" do
      create(:maintenance_record)

      expect(EcosystemHealingWorker).to have_received(:perform_async).with(kind_of(Integer))
    end
  end

  # Мітка `healing_pending` — «воркера ще не поставлено»: дзеркало `EwsAlert#notification_pending`.
  describe "healing mark" do
    it "is cleared by a successful enqueue" do
      expect(create(:maintenance_record).reload.healing_pending).to be(false)
    end

    it "is raised again by an edit of the action, the target, the time or the alert — and by nothing else" do
      tree = create(:tree)
      record = create(:maintenance_record, maintainable: tree)
      alert = create(:ews_alert, cluster: tree.cluster, tree: tree)

      record.update!(notes: "Reworded, the work stays the same.")
      expect(EcosystemHealingWorker).to have_received(:perform_async).once

      record.update!(ews_alert: alert)
      record.update!(maintainable: create(:tree, cluster: tree.cluster), ews_alert: nil)
      record.update!(action_type: :cleaning)
      record.update!(performed_at: 3.hours.ago)
      expect(EcosystemHealingWorker).to have_received(:perform_async).with(record.id).exactly(5).times
    end

    # Після коміту `saved_change_to_*` описує лише ОСТАННЄ збереження транзакції, тож як пускач він
    # загубив би зміну типу, за якою в тій самій транзакції йшла ще одна правка.
    it "survives a second save inside the same transaction" do
      record = create(:maintenance_record)
      described_class.transaction do
        record.update!(action_type: :cleaning)
        record.update!(notes: "Reworded within the same transaction.")
      end

      expect(EcosystemHealingWorker).to have_received(:perform_async).with(record.id).twice
    end

    # Цим шляхом ідуть і завод, і провізія: плату вже прошито, запис закомічено — виняток після
    # коміту читався б як провал прошивки.
    it "survives a Redis outage: the record stays, the mark waits for the sweep" do
      allow(EcosystemHealingWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)

      record = nil
      expect { record = create(:maintenance_record, :installation, system_generated: true) }.not_to raise_error
      expect(record.reload.healing_pending).to be(true)
    end
  end

  # 🔴 Привʼязана тривога закривається сама, а номер вводять руками: одна хибна цифра гасила як
  # «Відновлено» пожежу на дереві, куди ніхто не їздив.
  describe "the alert must be about the target" do
    let(:cluster) { create(:cluster) }
    let(:tree) { create(:tree, cluster: cluster) }
    let(:neighbour) { create(:tree, cluster: cluster) }
    let(:other_cluster) { create(:cluster, organization: cluster.organization) }

    def record_on(target, alert) = build(:maintenance_record, maintainable: target, ews_alert: alert)

    it "refuses the alert of another tree and the cluster-level alert of another cluster" do
      expect(record_on(tree, create(:ews_alert, cluster: cluster, tree: neighbour))).not_to be_valid
      expect(record_on(tree, create(:ews_alert, cluster: other_cluster, tree: nil))).not_to be_valid

      gateway = create(:gateway, cluster: other_cluster)
      record = record_on(gateway, create(:ews_alert, cluster: cluster, tree: tree))
      expect(record).not_to be_valid
      expect(record.errors).to be_of_kind(:ews_alert_id, :about_another_target)
    end

    it "accepts the tree's own alert, the cluster's alert, and a tree alert on the cluster's gateway" do
      gateway = create(:gateway, cluster: cluster)

      expect(record_on(tree, create(:ews_alert, cluster: cluster, tree: tree))).to be_valid
      expect(record_on(tree, create(:ews_alert, :fire, cluster: cluster, tree: nil))).to be_valid
      expect(record_on(gateway, create(:ews_alert, cluster: cluster, tree: neighbour))).to be_valid
    end

    # Тривога про шлюз дерева не має, а сам шлюз називає `uid` у параметрах: огляд Королеви Б гасив
    # HardFault Королеви А, бо кластер у них один.
    it "holds a gateway's alert to the gateway it names" do
      faulty, healthy = create_list(:gateway, 2, cluster: cluster)
      fault = create(:ews_alert, cluster: cluster, tree: nil, alert_type: :firmware_fault,
                                 message_key: "gateway_reset_fault", message_params: { uid: faulty.uid, cause: "iwdg" })

      expect(record_on(faulty, fault)).to be_valid
      expect(record_on(healthy, fault)).not_to be_valid
      expect(record_on(tree, fault)).not_to be_valid

      # Королеву замінили: її тривогу закриває запис про ту, що стала на її місце.
      faulty.destroy!
      expect(record_on(healthy, fault)).to be_valid
    end

    # Дерево переїхало в інший кластер уже після візиту: старий запис мусить лишатись виправним.
    it "judges the pair only when the pair changes" do
      record = record_on(tree, create(:ews_alert, :fire, cluster: cluster, tree: nil)).tap(&:save!)
      tree.update!(cluster: other_cluster)

      expect(described_class.find(record.id).update(notes: "Reworded after the tree moved.")).to be true
    end
  end

  # «Демонтаж» дерева виконується за секунди й назад не відкочується. Правка, що переводить його на
  # інше дерево чи іншу дію, стирала б єдине пояснення, чому перше дерево знято з флоту; а правка, що
  # СТАВИТЬ його, знімала б живе дерево одним хибним вибором — у чужому записі й під чужим імʼям.
  describe "a decommissioning is filed once, as a new record" do
    let(:record) { create(:maintenance_record, action_type: :decommissioning) }

    it "refuses turning an existing record into one" do
      inspection = create(:maintenance_record)

      expect(inspection.update(action_type: :decommissioning)).to be false
      expect(inspection.errors).to be_of_kind(:base, :decommissioning_needs_new_record)
    end

    # Шлюз «Демонтажу» не виконує (ARCH.76), тож другі двері — подати на шлюз і перевести на дерево.
    it "refuses retargeting a gateway's decommissioning to a tree" do
      on_gateway = create(:maintenance_record, action_type: :decommissioning, maintainable: create(:gateway))

      expect(on_gateway.update(maintainable: create(:tree))).to be false
      expect(on_gateway.errors).to be_of_kind(:base, :decommissioning_needs_new_record)
    end

    it "refuses changing its target or its action" do
      expect(record.update(maintainable: create(:tree))).to be false
      expect(record.errors).to be_of_kind(:base, :decommissioning_is_final)
      expect(described_class.find(record.id).update(action_type: :inspection)).to be false
    end

    it "still allows correcting everything else" do
      expect(record.update(notes: "The unit went back to the workshop.")).to be true
    end
  end

  # =========================================================================
  # FACTORY
  # =========================================================================
  describe "factory" do
    it "creates a valid default record" do
      expect(build(:maintenance_record)).to be_valid
    end

    it "creates a valid record with GPS and cost" do
      expect(build(:maintenance_record, :with_gps, :with_cost)).to be_valid
    end

    it "creates a valid hardware_verified record" do
      expect(build(:maintenance_record, :hardware_verified)).to be_valid
    end
  end

  # [UI.6] Дім правила «хто може мутувати запис». Доти воно жило приватним методом
  # контролера — тож ані UI, ані вкладений photos-контролер його не бачили, і обидва
  # через це його не мали. Тут пінимо саму ФОРМУЛУ; що компонент її слухається —
  # `spec/views`, що актор доїжджає з контролера — request-спеки.
  describe "#mutable_by?" do
    let(:organization) { create(:organization) }
    let(:author) { create(:user, :forester, organization: organization) }
    let(:record) { create(:maintenance_record, user: author) }

    it "дозволяє авторові" do
      expect(record.mutable_by?(author)).to be(true)
    end

    it "відмовляє іншому форестеру тієї ж організації" do
      other = create(:user, :forester, organization: organization)

      expect(record.mutable_by?(other)).to be(false)
    end

    it "дозволяє admin+ як override для аудиту" do
      admin = create(:user, :admin, organization: organization)

      expect(record.mutable_by?(admin)).to be(true)
    end

    it "відмовляє без актора (fail-closed)" do
      expect(record.mutable_by?(nil)).to be(false)
    end

    # ⚠️ Свідома межа предиката, а не прогалина: приналежність тримає асоціативний скоуп
    # у викликача (`acting_organization!.clusters` → `set_record`), тобто чужий запис до
    # предиката просто не доїжджає. Пін фіксує КОНТРАКТ — хто кличе цей метод, той
    # зобовʼязаний був дістати запис org-скоупленим запитом.
    it "про організацію не питає — це обовʼязок викликача" do
      foreign_admin = create(:user, :admin, organization: create(:organization))

      expect(record.mutable_by?(foreign_admin)).to be(true)
    end
  end

  # [UI.4] Третій продюсер стрічки подій дашборда. Дзеркало
  # `BlockchainTransaction#broadcast_ledger_signal` — і форма піна та сама, бо
  # клас дефекту той самий: механізм на місці, пускач наполовину мертвий, мовчить
  # усе, крім екрана.
  describe "broadcast_maintenance_signal" do
    before { allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to) }

    def maintenance_stream_for(organization)
      "maintenance_records_org_#{organization.id}_e#{organization.stream_epoch}"
    end

    # ⚠️ Організація ЦІЛІ, не автора: саме так стрічка добирає обслуговування
    # (`where(maintainable: [ org.trees, org.gateways ])`). Дерево тут навмисне з ЧУЖОГО
    # кластера — інакше приклад був би зелений і тоді, коли сигнал іде хибним шляхом, бо
    # обидві організації збігалися б.
    it "signals the owner of the serviced tree, not the author's own organization" do
      author = create(:user)
      owner = create(:organization)

      create(:maintenance_record, user: author, maintainable: create(:tree, cluster: create(:cluster, organization: owner)))

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to).with(maintenance_stream_for(owner))
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_later_to)
        .with(maintenance_stream_for(author.organization))
    end

    # Поява й зміна — одна реєстрація на дві події (`on: %i[create update]`).
    # Дві окремі реєстрації з тим самим іменем фільтра дали б ОДИН колбек з
    # опціями останньої, і половина пускача померла б тихо.
    it "signals again when the record is edited" do
      record = create(:maintenance_record)

      record.update!(notes: "Follow-up inspection after the storm.")

      expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_later_to)
        .with(maintenance_stream_for(record.maintainable.cluster.organization)).at_least(:twice)
    end

    # `trees.cluster_id` nullable (дерево без кластера нічиє), тож гілка досяжна.
    # `TurboStreams::Name.org` на `nil` кинув би `ArgumentError`, який власний `rescue`
    # зʼїв би у WARN — гард робить цю тишу СВІДОМОЮ.
    it "stays silent, and warns of nothing, when the tree stands in no cluster" do
      allow(Rails.logger).to receive(:warn)
      record = build(:maintenance_record, maintainable: build(:tree, cluster: nil))

      record.send(:broadcast_maintenance_signal)

      expect(Rails.logger).not_to have_received(:warn)
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_refresh_later_to)
    end

    # 🔴 Ціна тут не транзакція, а РОБОТА 👤-оператора в полі: `commit_records` має
    # `ensure` без `rescue`, тож виняток UI-декорації пролетів би нагору з `create!`
    # і вбив подання запису обслуговування заради оновлення чужого екрана.
    it "never lets a signal failure kill the field operator's submission" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_later_to).and_raise(StandardError, "cable down")
      allow(Rails.logger).to receive(:warn)

      expect { create(:maintenance_record) }.not_to raise_error
      expect(Rails.logger).to have_received(:warn).with(/broadcast_maintenance_signal/)
    end
  end

  # [UI.7, ⚖️ 2026-08-20] Дім критерію «залізо підтвердило обслуговування»:
  # пульс вузла ПІСЛЯ performed_at — єдиний канал, якого технік не контролює.
  # Межа несуча в ОБИДВА боки: пульс ДО не рахується (ефір міг бути до втручання),
  # відсутній пульс — тим паче.
  # =========================================================================
  # [E.20] СТАН ЗАЯВКИ НА БІОМАСУ — дім питання «чи чекає вона підпису»
  # =========================================================================
  describe "#biomass_claim_state" do
    let(:organization) { create(:organization) }
    let(:author)   { create(:user, :forester, organization: organization) }
    let(:auditor)  { create(:user, :forester, organization: organization) }
    let(:biomass)  { create(:maintenance_record, :biomass_extraction, :with_evidence, user: author) }

    it "is nil for every non-biomass action type — питання до них не стоїть" do
      expect(create(:maintenance_record, user: author).biomass_claim_state).to be_nil
    end

    it "reports :awaiting_attestation while the second pair of eyes is missing" do
      expect(biomass.biomass_claim_state).to eq(:awaiting_attestation)
    end

    # Підписана заявка стану не має: заявку CORC у зовнішній реєстр знято (W5).
    it "is nil once the second forester has signed" do
      biomass.attest!(auditor)

      expect(biomass.biomass_claim_state).to be_nil
    end
  end

  describe ".awaiting_attestation" do
    let(:author) { create(:user, :forester) }

    it "collects only unsigned biomass claims" do
      pending_claim = create(:maintenance_record, :biomass_extraction, :with_evidence, user: author)
      signed_claim  = create(:maintenance_record, :biomass_extraction, :with_evidence, :attested, user: author)
      plain         = create(:maintenance_record, user: author)

      ids = described_class.awaiting_attestation.pluck(:id)
      expect(ids).to include(pending_claim.id)
      expect(ids).not_to include(signed_claim.id, plain.id)
    end
  end

  # [E.20] Ратифікована незалежність — акаунт У організації власника + ДОГОВІР.
  # Підпис super_admin рятує орг з одним лісником від глухого кута, але це СЛАБША
  # форма, і поверхня мусить її показувати, а не ховати. Власник — організація ДЕРЕВА, і судиться
  # він у мить підпису: доти питали автора запису, а стирання акаунта забирає в людини організацію.
  describe "#attested_outside_owner_organization?" do
    let(:owner_org) { create(:organization) }
    let(:author)    { create(:user, :forester, organization: owner_org) }
    let(:colleague) { create(:user, :forester, organization: owner_org) }
    let(:tree)      { create(:tree, cluster: create(:cluster, organization: owner_org)) }
    let(:record)    { create(:maintenance_record, user: author, maintainable: tree) }

    def outside? = described_class.find(record.id).attested_outside_owner_organization?

    it "is false for an unsigned record" do
      expect(record.attested_outside_owner_organization?).to be false
    end

    it "is false when the attestor lives in the owner organization" do
      record.attest!(colleague)
      expect(outside?).to be false
    end

    it "is true when the platform signs from another organization" do
      record.attest!(create(:user, :super_admin, organization: create(:organization)))
      expect(outside?).to be true
    end

    it "does not turn a colleague's signature into an outside one once an account is erased" do
      record.attest!(colleague)

      Gdpr::AnonymizeUserService.call(author)
      expect(outside?).to be false
      Gdpr::AnonymizeUserService.call(colleague)
      expect(outside?).to be false
    end

    it "names the platform's signature even when the platform also filed the record" do
      record.update_columns(user_id: create(:user, :super_admin, organization: nil).id)
      described_class.find(record.id).attest!(create(:user, :super_admin, organization: nil))

      expect(outside?).to be true
    end
  end

  describe "#hardware_pulse_confirmed?" do
    # Запис подано в мить візиту; скільки минуло відтоді — задає приклад.
    def visit(ago, maintainable: create(:tree))
      travel_to(ago.ago) { create(:maintenance_record, maintainable: maintainable, performed_at: Time.current) }
    end

    let(:record) { visit(3.hours) }

    # 🔴 `last_seen_at` — мить, коли СЕРВЕР прийняв кадр, а Королева тримає кадри дерев до годинного
    # флашу. Кадр, переданий до ремонту, приходив після нього й «підтверджував» вузол, який мовчить.
    it "refuses a frame the Queen may have been holding since before the visit" do
      record = visit(30.minutes)
      record.maintainable.update!(last_seen_at: 10.minutes.ago)

      expect(record.hardware_pulse_confirmed?).to be false
    end

    # Королева штампується власним флашем — у неї затримки немає.
    it "takes a gateway's pulse as it is" do
      gateway = create(:gateway, last_seen_at: 10.minutes.ago)

      expect(visit(30.minutes, maintainable: gateway).hardware_pulse_confirmed?).to be true
    end

    # 🔴 Час візиту вписує той самий технік, якого звірка й перевіряє: «учора» замість «сьогодні»
    # позичало кадр, переданий ще до ремонту, і вузол, що після нього замовк, діставав «підтвердило».
    # Годинник, якого він не тримає, — серверний: поріг не раніший, ніж прийнято цю заяву.
    describe "a claimed visit time cannot borrow a pulse older than the claim" do
      let(:units) { [ create(:tree, last_seen_at: 40.minutes.ago), create(:gateway, last_seen_at: 40.minutes.ago) ] }

      it "refuses a backdated new record" do
        records = units.map { |unit| create(:maintenance_record, maintainable: unit, performed_at: 1.day.ago) }

        expect(records.map(&:hardware_pulse_confirmed?)).to eq([ false, false ])
      end

      it "refuses an old record whose time was rewritten today" do
        records = units.map { |unit| visit(5.days, maintainable: unit) }
        records.each { |record| record.update!(performed_at: 1.day.ago) }

        expect(records.map { |record| record.reload.hardware_pulse_confirmed? }).to eq([ false, false ])
      end

      # Кадр, переданий до ремонту, Королева віддає й після подання: затримка лягає поверх обох моментів.
      it "keeps the Queen's hold on top of the claim, too" do
        record = travel_to(30.minutes.ago) { create(:maintenance_record, performed_at: 1.day.ago) }
        record.maintainable.update!(last_seen_at: 10.minutes.ago)

        expect(record.hardware_pulse_confirmed?).to be false
      end
    end

    it "confirms when the unit pulsed after the maintenance" do
      record.maintainable.update!(last_seen_at: 10.minutes.ago)
      expect(record.hardware_pulse_confirmed?).to be true
    end

    it "refuses when the last pulse predates the maintenance" do
      record.maintainable.update!(last_seen_at: 4.hours.ago)
      expect(record.hardware_pulse_confirmed?).to be false
    end

    it "refuses when the unit never pulsed at all" do
      record.maintainable.update!(last_seen_at: nil)
      expect(record.hardware_pulse_confirmed?).to be false
    end

    it "refuses when the maintainable is gone (nullified FK on a deleted unit)" do
      record.update_columns(maintainable_id: nil, maintainable_type: nil)
      expect(record.reload.hardware_pulse_confirmed?).to be false
    end

    it "refuses on a record without performed_at (unsaved / insert_all path)" do
      # Гард на blank існує саме тому, що предикат питають і до валідацій.
      expect(described_class.new.hardware_pulse_confirmed?).to be false
    end
  end

  # =========================================================================
  # [E.20] «АТЕСТАТОР ≠ БЕНЕФІЦІАР» — друга пара очей
  # ⚖️ founder 2026-08-24: незалежність тримає ДОГОВІР, а код стереже єдине, що
  # взагалі здатен, — що підписав НЕ той, хто написав.
  # =========================================================================
  describe "#attest!" do
    let(:organization) { create(:organization) }
    let(:author) { create(:user, :forester, organization: organization) }
    let(:auditor) { create(:user, :forester, organization: organization) }
    let(:record) { create(:maintenance_record, user: author) }

    it "records the attestor and the moment" do
      freeze_time do
        expect(record.attest!(auditor)).to be_truthy
        expect(record.reload.attestor).to eq(auditor)
        expect(record.attested_at).to eq(Time.current)
        expect(record).to be_attested
      end
    end

    # 🔴 Ядро присуду: самозвіт — рівно те, проти чого стоїть увесь won't-do
    # гільдії. Без цієї гілки поле лишалось би декорацією.
    it "refuses self-attestation by the record's own author" do
      expect { record.attest!(author) }.to raise_error(described_class::SelfAttestation)
      expect(record.reload).not_to be_attested
    end

    # Правка підписанта, закомічена вже після того, як його запит прочитав рядок: перевірка під
    # замком бачить свіжий перелік редакторів.
    it "refuses an editor whose edit landed after the record was loaded" do
      stale = described_class.find(record.id)
      described_class.where(id: record.id).update_all(edited_by_ids: [ auditor.id ])

      expect { stale.attest!(auditor) }.to raise_error(described_class::SelfAttestation)
      expect(record.reload).not_to be_attested
    end

    it "keeps both editors when two edits overlap" do
      first = create(:user, :admin, organization: organization)
      stale = described_class.find(record.id)
      [ [ described_class.find(record.id), first ], [ stale, author ] ].each_with_index do |(copy, editor), i|
        copy.notes = "Reworded by editor number #{i} of this record."
        copy.record_editor(editor)
        copy.save!
      end

      expect { record.reload.attest!(first) }.to raise_error(described_class::SelfAttestation)
    end

    # Дзеркало `EwsAlert#claim!`: повтор не сміє зсувати ЧАС засвідчення — саме
    # штамп робить запис доказом.
    # 🔴 [SEC.37] Подвійний клік ТОГО САМОГО засвідчувача: другий запит несе застарілий
    # рядок, минає ранній вихід і під замком бачить уже засвідчене — це не «інша особа».
    it "treats the same auditor's stale double-click as a no-op, not a conflict" do
      stale = described_class.find(record.id)
      record.attest!(auditor)

      expect(stale.attest!(auditor)).to be true
      expect(record.reload.attestor).to eq(auditor)
    end

    it "is a no-op on re-attestation by the same auditor" do
      record.attest!(auditor)
      original = record.reload.attested_at

      travel 20.minutes do
        expect(record.attest!(auditor)).to be_truthy
        expect(record.reload.attested_at).to eq(original)
      end
    end

    it "reports a fresh record as not attested" do
      expect(record).not_to be_attested
      expect(record.attestor).to be_nil
    end

    # ⚖️ [E.20, 2026-08-25] Друга незворотна ланка переїхала сюди ж: смерть
    # дерева оголошує ПІДПИС. Доти її виконувала одна людина одним рядком форми,
    # без жодної передумови, і відкату `deceased` не має.
    it "declares the tree deceased — the terminal step needs the second pair of eyes" do
      tree = create(:tree, status: :active)
      biomass = create(:maintenance_record, :biomass_extraction, :with_evidence,
                       user: author, maintainable: tree)

      expect { biomass.attest!(auditor) }
        .to change { tree.reload.status }.from("active").to("deceased")
    end

    # Той самий день: обладнання з мертвого дерева зняли («Демонтаж» одразу робить його
    # `removed`), а деревину вилучили. Без виходу `removed → deceased` заявка не підписувалась
    # ніколи: тип назад не міняється, і кожен клік давав 500.
    it "declares a tree deceased after its equipment was already decommissioned" do
      tree = create(:tree, status: :active)
      biomass = create(:maintenance_record, :biomass_extraction, :with_evidence,
                       user: author, maintainable: tree)
      tree.decommission!

      expect { described_class.find(biomass.id).attest!(auditor) }
        .to change { tree.reload.status }.from("removed").to("deceased")
      expect(biomass.reload).to be_attested
    end

    it "leaves a non-biomass target alive" do
      tree = create(:tree, status: :active)
      inspection = create(:maintenance_record, user: author, maintainable: tree,
                                               action_type: :inspection)

      expect { inspection.attest!(auditor) }.not_to change { tree.reload.status }
    end

    # 🔴 Смерть і підпис — в ОДНІЙ транзакції: заатестований запис, що не змінив
    # статус дерева, стверджував би виконану дію, якої не сталося (самосвідчення).
    it "rolls the signature back when the terminal transition fails" do
      tree = create(:tree, status: :active)
      biomass = create(:maintenance_record, :biomass_extraction, :with_evidence,
                       user: author, maintainable: tree)
      allow_any_instance_of(Tree).to receive(:declare_deceased!).and_raise(ActiveRecord::Rollback)

      biomass.attest!(auditor)

      expect(biomass.reload).not_to be_attested
      expect(tree.reload.status).to eq("active")
    end

    # 🔴 [SEC.37] «Хто й коли підписав» і є доказом: другий засвідчувач на вже
    # засвідченому записі дістає відмову, а не перезаписує першого.
    it "refuses a second attester and keeps the first signature" do
      record.attest!(auditor)
      first_at = record.reload.attested_at
      second = create(:user, :forester, organization: organization)

      travel 20.minutes do
        expect { record.attest!(second) }.to raise_error(described_class::AlreadyAttested)
      end
      expect(record.reload.attestor).to eq(auditor)
      expect(record.attested_at).to eq(first_at)
    end
  end

  # 🔒 [SEC.37, ⚖️ founder 2026-10-24] Засвідчений запис незмінний: помилку виправляє
  # новий запис. Пише після підпису лише СИСТЕМА — `verify`.
  describe "attested record is frozen" do
    let(:author) { create(:user, :forester) }
    let(:auditor) { create(:user, :forester, organization: author.organization) }
    let(:record) { create(:maintenance_record, user: author).tap { |r| r.attest!(auditor) } }

    it "refuses editing the testimony under the signature" do
      expect(record.update(notes: "Rewritten after the auditor signed it.")).to be false
      expect(record.errors[:base]).to include(
        I18n.t("activerecord.errors.models.maintenance_record.attributes.base.attested_record_frozen")
      )
      expect(record.reload.notes).not_to eq("Rewritten after the auditor signed it.")
    end

    # Fail-closed: присуд поіменно назвав свідчення, а колонка поза переліком
    # писачів замерзає сама — і саме це несе форма «перелічено те, що пишеться».
    it "freezes a column the verdict did not name" do
      expect(record.update(labor_hours: 3)).to be false
    end

    it "refuses a photo added after the signature" do
      record.photos.attach(io: StringIO.new("late"), filename: "late.jpg", content_type: "image/jpeg")

      expect(record.reload.photos).to be_empty
    end

    # Правка, що прочитала рядок ДО підпису, а зберігає ПІСЛЯ нього: замок мусить читати базу, не
    # памʼять запиту — інакше під чужим підписом опиняється зміст, якого ніхто не засвідчував.
    it "refuses an edit loaded before the signature and saved after it" do
      draft = create(:maintenance_record, user: author)
      stale = described_class.find(draft.id)
      draft.attest!(auditor)

      expect(stale.update(notes: "Landed right after the signature.")).to be false
      expect(stale.errors).to be_of_kind(:base, :attested_record_frozen)
      expect(stale.reload.update(hardware_verified: true)).to be true
    end

    it "keeps the system writer open — the hardware pulse flag" do
      expect(record.update(hardware_verified: true)).to be true
    end

    it "locks the photos of any attested record, not only of the evidence types" do
      expect(record.action_type).to eq("inspection")
      expect(record).to be_evidence_locked
    end

    # Дзеркало: до підпису запис правиться — замок ставить ПІДПИС, не створення.
    it "leaves an unattested record editable" do
      draft = create(:maintenance_record, user: author)

      expect(draft.update(notes: "Corrected by the author before any signature.")).to be true
    end
  end

  # [UI.7] «Залізо підтвердило» сказано про конкретний вузол і конкретний час. Доти позначка
  # переживала їх зміну, а кнопку повторної звірки сторінка на такому записі вже ховала.
  describe "the hardware verdict falls with what it was about" do
    let(:record) { create(:maintenance_record, :hardware_verified, performed_at: 26.hours.ago) }

    it "drops the flag when the moment or the target is corrected" do
      other = create(:maintenance_record, :hardware_verified)
      record.update!(performed_at: 1.minute.ago)
      other.update!(maintainable: create(:tree))

      expect(record.reload.hardware_verified).to be(false)
      expect(other.reload.hardware_verified).to be(false)
    end

    # Звірка закомітилась, поки правка ще тримала рядок без позначки: у памʼяті знімати нічого, а в базі є.
    it "drops a flag set after the edit had read the record" do
      visit = create(:maintenance_record, performed_at: 26.hours.ago)
      stale = described_class.find(visit.id)
      visit.update!(hardware_verified: true)
      stale.update!(performed_at: 1.minute.ago)

      expect(visit.reload.hardware_verified).to be(false)
    end

    it "keeps it through an edit of anything else" do
      record.update!(notes: "Reworded, the visit stays the same.")

      expect(record.reload.hardware_verified).to be(true)
    end
  end

  # 🔴 Двері нижче судять тип і ціль, які правка ПРОЧИТАЛА. Поки вона рахувала суми фото, запис міг
  # стати «Ремонтом» — і «Огляд → Очищення» зі старої копії мовчки знімав би з нього замок доказу.
  describe "an edit of a row that moved in the meantime" do
    let(:record) { create(:maintenance_record) }
    let!(:stale) { described_class.find(record.id) }

    it "is refused when the type changed, and the evidence stays locked" do
      record.photos = [ { io: StringIO.new("after"), filename: "after.jpg", content_type: "image/jpeg" } ]
      record.update!(action_type: :repair)

      expect(stale.update(action_type: :cleaning)).to be false
      expect(stale.errors).to be_of_kind(:base, :changed_meanwhile)
      expect(record.reload).to be_evidence_locked
    end

    it "is refused when the target changed — the notes were about another tree" do
      record.update!(maintainable: create(:tree))

      expect(stale.update(notes: "Written while looking at the first tree.")).to be false
    end

    it "passes once the record is read again" do
      record.update!(maintainable: create(:tree))

      expect(stale.reload.update(notes: "Written after opening the record again.")).to be true
    end
  end

  # 🔴 [E.20] Односторонні двері: без них замок доказу знімається одним enum-полем.
  describe "biomass claim is one-way" do
    it "refuses flipping a filed biomass claim back to another action type" do
      record = create(:maintenance_record, :biomass_extraction, :with_evidence)

      expect(record.update(action_type: :inspection)).to be false
      expect(record.errors[:action_type]).to be_present
      expect(record.reload.action_type).to eq("biomass_extraction")
    end

    # Підпис під заявкою оголошує дерево мертвим, а шлюз померти не може: доти `attest!` на
    # такій заявці падав `NoMethodError`, тобто теж 500 без виходу.
    it "refuses a biomass claim whose target is not a tree — filed or retargeted" do
      on_gateway = build(:maintenance_record, :biomass_extraction, :with_evidence, maintainable: create(:gateway))
      claim = create(:maintenance_record, :biomass_extraction, :with_evidence)

      expect(on_gateway).not_to be_valid
      expect(on_gateway.errors).to be_of_kind(:maintainable, :biomass_claim_needs_tree)
      expect(claim.update(maintainable: create(:gateway))).to be false
    end

    # 🔴 Той самий обхід на ремонті й монтажі: «Огляд» замка не має, тож зміна типу відмикала «×»,
    # кадри знищувались, і «Ремонт» повертали вже з іншим фото.
    it "refuses taking a repair or an installation out of the evidence lock" do
      %i[repair installation].each do |type|
        record = create(:maintenance_record, type, :with_evidence)

        expect(record.update(action_type: :inspection)).to be(false), type.to_s
        expect(record.errors).to be_of_kind(:action_type, :evidence_type_is_final)
      end
    end

    it "still allows moving between the types that keep the lock" do
      record = create(:maintenance_record, :repair, :with_evidence)

      expect(record.update(action_type: :installation)).to be true
    end

    # Дзеркало: інші типи лишаються редагованими — правило вузьке за наміром.
    it "still allows correcting a non-biomass action type" do
      record = create(:maintenance_record, action_type: :inspection)

      expect(record.update(action_type: :cleaning)).to be true
    end
  end

  # ⚖️ [SEC.37, founder 2026-10-25] Дім зони, у якій читається й друкується момент запису.
  describe "#site_time_zone [SEC.37]" do
    it "is the zone of the tree's site" do
      tree = build(:tree, cluster: build(:cluster, time_zone: "Asia/Tokyo"))

      expect(build(:maintenance_record, maintainable: tree).site_time_zone.tzinfo.identifier).to eq("Asia/Tokyo")
    end

    it "is the zone of the gateway's site" do
      gateway = build(:gateway, cluster: build(:cluster, time_zone: "America/Manaus"))

      expect(build(:maintenance_record, maintainable: gateway).site_time_zone.tzinfo.identifier)
        .to eq("America/Manaus")
    end

    it "is nil while the target is unknown — no zone is invented" do
      expect(described_class.new.site_time_zone).to be_nil
    end
  end

  # [SEC.37] Цифри, якими форма друкує момент: з ними правка звіряє, чи момент змінено.
  describe "#performed_at_site_digits [SEC.37]" do
    it "prints the moment in the site zone, without seconds" do
      tree = build(:tree, cluster: build(:cluster, time_zone: "Asia/Tokyo"))
      record = build(:maintenance_record, maintainable: tree, performed_at: Time.utc(2026, 5, 20, 3, 0, 37))

      expect(record.performed_at_site_digits).to eq("2026-05-20T12:00")
    end

    it "falls back to the application zone when the target has no site" do
      record = described_class.new(performed_at: Time.utc(2026, 5, 20, 3, 0, 0))

      expect(record.performed_at_site_digits).to eq("2026-05-20T03:00")
    end

    it "is nil without a moment" do
      expect(described_class.new.performed_at_site_digits).to be_nil
    end
  end
end
