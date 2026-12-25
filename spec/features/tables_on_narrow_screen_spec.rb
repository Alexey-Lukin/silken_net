# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [UI.3] Лісник тримає телефон: на 390 px права частина таблиці — разом із дією рядка — лежала за краєм, і ніщо на екрані
# про неї не казало. На планшеті сторчма — теж, хоч вікно й ширше: чверть його забирає меню [ARCH.108]. Нижче браузера цього
# не видно: розмітка на кожній ширині та сама.
RSpec.describe "Таблиці на вузькому екрані", :js do
  let(:organization) { create(:organization, name: "Черкаське лісництво") }
  let(:cluster)      { create(:cluster, organization: organization, name: "Холодний Яр, квартал 14") }
  let(:family)       { create(:tree_family, name: "Сосна звичайна", scientific_name: "Pinus sylvestris") }
  let(:tree)         { create(:tree, cluster: cluster, tree_family: family) }
  let(:actuator)     { create(:actuator, gateway: create(:gateway, cluster: cluster)) }
  let(:password)     { "tables-on-narrow-1" }
  # Телефон · планшет сторчма й упоперек · ноутбук. Між ними — обидва боки порога карток: 885 px, де найширша таблиця вже не
  # вмістилась би, і 946, де їй лишилось місця рівно на те, щоб бути таблицею; і обидва боки порога повних полів: 1074, де
  # з ними довгий рядок пішов би за край, і 1090, де вже ні.
  let(:windows) { [ 390, 768, 885, 946, 1024, 1074, 1090, 1280 ] }
  # Довге прізвище й найдовша дія: з коротшими словами рядок вміщався б і там, де справжній — ні.
  let!(:user) do
    create(:user, :super_admin, organization: organization, password: password, first_name: "Олена", last_name: "Кропивницька")
  end
  let!(:record)      { create(:maintenance_record, maintainable: tree, user: user, action_type: :decommissioning) }
  let!(:log)         { create(:audit_log, user: user, auditable: cluster) }
  let!(:firmware)    { create(:bio_contract_firmware) }
  let!(:neighbour)   { create(:organization, name: "Канівський заповідник") }
  let!(:alert)       { create(:ews_alert, :fire, cluster: cluster, tree: tree) }

  before { create(:actuator_command, actuator: actuator, user: user) }

  after { page.current_window.resize_to(1440, 900) }

  def open_at(width)
    page.current_window.resize_to(width, 844)
    sign_in_as(user, password: password)
  end

  def tables
    [ "/alerts", "/alerts/#{alert.id}", "/maintenance_records", "/users", "/firmwares", "/audit_logs", "/organizations",
      "/organizations/#{organization.id}", "/tree_families", "/trees/#{tree.id}", "/clusters/#{cluster.id}", "/actuators/#{actuator.id}" ]
  end

  # Заголовки стовпців, чиїх комірок не видно цілком або не впізнати: у рядка-картки шапки над собою вже немає, тож назву
  # несе сама комірка. Лише дія рядка обходиться без неї — вона і є слово.
  def lost_columns
    page.evaluate_script(<<~JS)
      (() => {
        const table = document.querySelector("main table")
        const edge = table.parentElement.getBoundingClientRect().right
        const lost = (cell, title) => {
          if (cell.getBoundingClientRect().right > edge) return true
          if (getComputedStyle(cell).display === "table-cell") return false

          return cell.dataset.label ? cell.dataset.label !== title : !cell.querySelector("a, button")
        }
        return [...table.tHead.rows[0].cells].map((header) => header.textContent)
          .filter((title, column) => [...table.tBodies[0].rows].some((row) => lost(row.cells[column], title)))
      })()
    JS
  end

  def on_each_window
    windows.filter_map do |width|
      page.current_window.resize_to(width, 844)
      lost = yield
      "#{width} px: #{lost.map(&:inspect).join(' · ')}" if lost.any?
    end
  end

  it "показує кожну комірку — з її назвою, чотирма мовами, на кожній ширині" do
    sign_in_as(user, password: password)

    lost = I18n.available_locales.product(tables).flat_map do |locale, path|
      visit_ok "#{path}?locale=#{locale}"
      on_each_window { lost_columns }.map { |found| "#{locale} #{path}, #{found}" }
    end

    expect(lost).to be_empty, "За краєм або без назви:\n#{lost.join("\n")}"
  end

  # Рядок телеметрії приїздить стрімом і назв не несе: їх публікує сторінка (`04_04 §17.2`).
  it "показує кожну комірку й того рядка, що приїхав стрімом" do
    sign_in_as(user, password: password)
    visit_ok "/telemetry/live?locale=uk"
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    summary = TelemetryUnpackerService::Summary.new(records: 12, committed: 11, statuses: { stress: 1 }, panics: 0)
    UnpackTelemetryWorker.new.send(:broadcast_to_matrix, create(:gateway, cluster: cluster), summary)
    expect(page).to have_css("##{Telemetry::LiveStream::FEED_TARGET} td", count: 4)

    lost = on_each_window do
      page.evaluate_script(<<~JS)
        (() => {
          const table = document.querySelector("main table")
          const edge = table.parentElement.getBoundingClientRect().right
          return [...table.tBodies[0].rows[0].cells].map((cell, column) => [cell, table.tHead.rows[0].cells[column].textContent])
            .filter(([cell, title]) => cell.getBoundingClientRect().right > edge ||
              (getComputedStyle(cell).display !== "table-cell" && getComputedStyle(cell, "::before").content !== JSON.stringify(title)))
            .map(([, title]) => title)
        })()
      JS
    end

    expect(lost).to be_empty, "За краєм або без назви:\n#{lost.join("\n")}"
  end

  # Другий бік порога: картка бере стільки рядків, скільки в таблиці стовпців, і на ноутбуці журнал виріс би вшестеро.
  it "лишає на ноутбуці таблицю таблицею, навіть коли поруч стоїть друга колонка" do
    open_at 1280

    cards = tables.reject do |path|
      visit_ok "#{path}?locale=uk"
      page.evaluate_script("getComputedStyle(document.querySelector('main table')).display") == "table"
    end

    expect(cards).to be_empty
  end

  # Палець там, де дію видно. `click` сам догорнув би таблицю вбік, а людина про цю прокрутку не знає.
  def tap_on(selector)
    x, y = find("main table #{selector}").evaluate_script(<<~JS)
      (() => {
        this.scrollIntoView({ block: "center" })
        this.closest("table").parentElement.scrollLeft = 0
        const { left, top, width, height } = this.getBoundingClientRect()
        return [ left + width / 2, top + height / 2 ]
      })()
    JS
    page.driver.browser.mouse.click(x: x, y: y)
  end

  {
    "запис обслуговування" => -> { [ "/maintenance_records", "/maintenance_records/#{record.id}" ] },
    "журнал дій людини"    => -> { [ "/users", "/audit_logs?user_id=#{user.id}" ] },
    "запис аудиту"         => -> { [ "/audit_logs", "/audit_logs/#{log.id}" ] },
    "сектор організації"   => -> { [ "/organizations/#{organization.id}", "/clusters/#{cluster.id}" ] }
  }.each do |destination, route|
    it "відкриває з телефона #{destination} дотиком до рядка" do
      open_at 390
      list, target = instance_exec(&route)
      visit_ok "#{list}?locale=uk"

      tap_on "a[href='#{target}']"

      expect(page).to have_current_path(target)
    end
  end

  it "замовляє з телефона еволюцію дотиком до рядка" do
    open_at 390
    visit_ok "/firmwares?locale=uk"

    question = dismiss_confirm { tap_on "form[action='/firmwares/#{firmware.id}/deploy'] button" }

    expect(question).to include(organization.name)
  end

  it "перемикає з телефона організацію дотиком до рядка" do
    open_at 390
    visit_ok "/organizations?locale=uk"

    tap_on "form[action='/organizations/#{neighbour.id}/switch'] button"

    expect(page).to have_css("#flash_polite", text: /#{neighbour.name}/i)
  end
end
