# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Provisioning::New do
  # Реальні незбережені записи: `collection_select` бере з них лише `:id`/`:name`,
  # тож виготовлені доти `model_name`/`to_key`/`to_param` були мертвими стабами —
  # оголошеним контрактом із фреймворком, якого жоден приклад не перевіряв.
  def build_cluster(id: 1, name: "Carpathian-Alpha") = Cluster.new(id: id, name: name)
  def build_family(id: 1, name: "Oak") = TreeFamily.new(id: id, name: name)

  # Причини провалу провіжнінгу приходять на `:base` (`render_new_with_errors`
  # добудовує порожній `Tree`, коли пристрій ще не збудовано), тож `full_messages`
  # віддає їх ДОСЛІВНО. Доти фікстура імітувала атрибутну помилку про поле
  # `hardware_uid`, якого на `Tree` немає, — форму, якої цей тракт не виробляє.
  def device_with_error(message)
    Tree.new.tap { |t| t.errors.add(:base, message) }
  end

  let(:clusters) { [ build_cluster ] }
  let(:families) { [ build_family ] }
  let(:html)     { render_component(clusters: clusters, families: families) }

  # 🔴 [UI.3] Носій «мітка ⟷ контрол» стояв на ТРЬОХ формах із десяти: решта дістала
  # код-міграцію без піна, тож зламаний `for=` лишався зеленим (виміряно мутацією на
  # `maintenance/form`). Ліхтар проти вакууму обовʼязковий — форма без міток зробила
  # б приклад порожнім, а порожнє «порушень нема» читається як здоровʼя.
  it "associates every label with a real form control" do
    doc = Nokogiri::HTML5.fragment(html)

    expect(doc.css("label")).not_to be_empty, "no labels rendered — the pin would be vacuous"
    expect(LabelAssociation.orphan_labels(doc).map { |l| l.text.strip }).to be_empty
  end

  describe "header section" do
    # [I18N.1-нейминг] Заголовок компонента був підмножиною заголовка сторінки
    # («Hardware Initiation» проти «Hardware Initiation Ritual»).
    it "does not duplicate the page name the layout already renders" do
      expect(html).not_to include("Hardware Initiation")
    end

    # [HW.54 Р10] Ні біометрії, ні 40 років: вузол лише привʼязується до дерева.
    it "renders the node-binding subtitle" do
      expect(html).to include("Binding the node to its tree")
    end
  end

  describe "form fields" do
    # [UI.3] Асоціація мітка↔контрол. Форма взята з `sessions/new_spec` —
    # єдиного місця в дереві, де ця вісь пінилась як асоціація, а не як
    # присутність рядка. ⚠️ Ліхтар обовʼязковий: без нього приклад зелений на
    # сторінці БЕЗ жодної мітки, тобто саме там, де дефект найгірший. І пін
    # цілить у РЕЗОЛЮЦІЮ `for` проти реальних `id`, а не в наявність `for=`:
    # сусідній `tree_families/form_spec` робить друге й лишається зеленим при
    # `for`, що вказує в нікуди.
    it "associates every label with a real form control" do
      doc = Nokogiri::HTML5.fragment(html)
      labels = doc.css("label")
      control_ids = doc.css("input, select, textarea").filter_map { |n| n["id"] }

      expect(labels.size).to eq(6), "очікувались 6 міток — пін інакше вакуумний"
      orphans = labels.reject { |l| l["for"].present? && control_ids.include?(l["for"]) }
      expect(orphans.map { |l| l.text.strip }).to be_empty
    end

    it "renders hardware_uid field" do
      expect(html).to include("hardware_uid")
    end

    it "renders Physical Crystal ID label" do
      expect(html).to include("Physical Crystal ID")
    end

    it "renders device_type select with Soldier option" do
      expect(html).to include("Soldier")
    end

    it "renders device_type select with Queen option" do
      expect(html).to include("Queen")
    end

    it "renders cluster selection" do
      expect(html).to include("Carpathian-Alpha")
    end

    it "renders family selection" do
      expect(html).to include("Oak")
    end

    it "renders latitude field" do
      expect(html).to include("latitude")
    end

    it "renders longitude field" do
      expect(html).to include("longitude")
    end
  end

  # Перший рядок списку — не вибір людини: доки сектор і вид не названо, форма каже
  # «оберіть», а не мовчки підставляє найближчий за абеткою.
  describe "unchosen lists" do
    let(:page) { Nokogiri::HTML5.fragment(html) }

    it "opens on the prompt, not on the first sector" do
      select = page.at_css("select[name='provisioning[cluster_id]']")

      expect(select["required"]).to be_present
      expect(select.at_css("option")["value"]).to eq("")
      expect(select.css("option[selected]")).to be_empty
    end

    # Королева виду не має — `required` тут не пустив би її форму в браузері.
    it "opens the species on the prompt without demanding it from a Queen" do
      select = page.at_css("select[name='provisioning[family_id]']")

      expect(select["required"]).to be_nil
      expect(select.at_css("option")["value"]).to eq("")
    end
  end

  describe "submit button" do
    it "renders BIND HARDWARE TO MATRIX button" do
      expect(html).to include("BIND HARDWARE TO MATRIX")
    end
  end

  describe "error display" do
    it "renders validation errors when device has errors" do
      message = I18n.t("flash.provisioning.uid_taken", uid: "SNET-Q-AABB0011")
      html = render_component(
        clusters: clusters, families: families, device: device_with_error(message)
      )
      expect(html).to include("Initiation Failed")
      # Дослівно, без префікса атрибута: причина з guard-клаузи їде на `:base`,
      # і саме це відрізняє її від модельної валідації в очах лісника.
      expect(html).to include(message)
    end

    it "does not render error section when device is nil" do
      expect(html).not_to include("Initiation Failed")
    end
  end
end
