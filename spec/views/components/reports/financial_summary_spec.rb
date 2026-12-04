# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reports::FinancialSummary do
  # Склад ключів і типи — з `Api::V1::ReportsController#financial_summary`, який
  # цей хеш і будує: `Organization#total_contracted` підсумовує `total_service_fee.to_f`,
  # тобто Float; лічильники — Integer. ⊕ [DOC-T.131 · W1] Розбивку грошових транзакцій за
  # статусом (`blockchain_transactions`) знято разом із таблицею.
  #
  # ✅ [ARCH.90, присуд founder 2026-08-13] Розходження ЗАКРИТО, і фікстура тепер
  # описує обидві половини присуду. Доти вона стояла тут як ліхтар: `network_emission`
  # був у ній САМЕ ТОМУ, що компонент його не читав (чотири ключі проти пʼяти), а
  # пін на відсутність свідомо не ставився, щоб не зацементувати дірку.
  # Тепер: (1) мережевого блоку немає зовсім — його джерело, субграф, знято зі
  # зрізом W5 (DOC-T.131); (2) премія, що з нього пішла окремим org-скоупленим ключем,
  # знята зрізом W3 (⚖️ «П4 — W3», Р2) — звітна величина без руху грошей.
  def report_data(total_contracted: 75_000.0, active_contracts: 12, total_contracts: 20)
    {
      total_contracted: total_contracted,
      active_contracts: active_contracts,
      total_contracts: total_contracts
    }
  end

  let(:org)  { Organization.new(name: "GreenFund") }
  let(:data) { report_data }
  let(:html) { render_component(organization: org, data: data) }

  describe "header section" do
    it "renders Financial Summary Report label" do
      expect(html).to include("Financial Summary Report")
    end

    it "renders organization name" do
      expect(html).to include("GreenFund")
    end

    it "renders generated timestamp" do
      expect(html).to include("Generated:")
    end
  end

  describe "stat cards" do
    it "renders Total Contracted stat card" do
      # Service wording, not investment wording — BIZ.22 / 00_04 §1. The label moved
      # from "Total Invested"; the i18n KEY (`metrics.total_invested`) deliberately did
      # not, since keys are never shown to a user.
      expect(html).to include("Total Contracted")
    end

    # Плата за послугу номінована в USD (`00_04 §5`) — і саме тут підпис це каже
    # ПРАВДИВО, на відміну від сусідів, де той самий стовпчик підписано карбоновим
    # тікером (`I18N.1`). Пін тримає обидві половини одним вузлом: масштаб Float
    # (модель підсумовує `.to_f`) і саму одиницю, тож «уніфікація» підпису під SCC
    # почервонить поіменно.
    it "prints the contracted sum as a Float beside its USD unit" do
      expect(html).to include(%(<span class="text-tiny text-gaia-text-muted font-mono">USD</span>))
      expect(html).to include(">75000.0<")
    end

    it "renders Active Contracts stat card" do
      expect(html).to include("Active Contracts")
    end

    it "renders Total Contracts stat card" do
      expect(html).to include("Total Contracts")
    end
  end

  it "renders no blockchain breakdown (W1)" do
    expect(html).not_to include("Blockchain Transactions Breakdown")
  end

  describe "footer" do
    it "renders generated at footer" do
      expect(html).to include("Report generated at")
    end

    it "includes organization name in footer" do
      expect(html).to include("GreenFund")
    end
  end
end
