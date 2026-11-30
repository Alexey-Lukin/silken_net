# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "csv"

RSpec.describe Api::V1::ReportsController, type: :request do
  let(:organization) { create(:organization) }
  let(:user) { create(:user, organization: organization) }
  let(:api_token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  describe "GET /reports" do
    it "returns a summary report for the organization" do
      get "/reports", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      body = response.parsed_body
      expect(body["organization"]).to eq(organization.name)
      expect(body["summary"]).to include("total_trees", "health_score", "total_carbon_points")
      expect(body["available_reports"]).to include("carbon_absorption", "financial_summary")
    end
  end

  describe "GET /reports/carbon_absorption" do
    it "returns a carbon absorption report as JSON" do
      get "/reports/carbon_absorption", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      body = response.parsed_body
      expect(body["report"]).to eq("carbon_absorption")
      expect(body["data"]).to include("total_carbon_points", "wallets_count")
    end

    it "returns a carbon absorption report as CSV" do
      get "/reports/carbon_absorption.csv", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/csv")

      rows = CSV.parse(response.body)
      expect(rows[0]).to eq([ "Carbon Absorption Report" ])
      expect(rows[1][0]).to eq("Organization")
      expect(rows[1][1]).to eq(organization.name)
      expect(rows[4]).to eq(%w[Metric Value])
      expect(rows[5][0]).to eq("Total Carbon Points")
    end

    it "returns a carbon absorption report as PDF" do
      get "/reports/carbon_absorption.pdf", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("application/pdf")
      expect(response.body).to start_with("%PDF")
    end
  end

  describe "GET /reports/financial_summary" do
    it "returns a financial summary report as JSON" do
      get "/reports/financial_summary", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      body = response.parsed_body
      expect(body["report"]).to eq("financial_summary")
      expect(body["data"]).to include("total_contracted", "blockchain_transactions")
    end

    # [S6.16] Один згрупований прохід замінив чотири окремі COUNT — і доти ці ЧОТИРИ
    # ЧИСЛА не пінував жоден приклад (перевірялась лише ПРИСУТНІСТЬ ключа). Небезпека
    # конкретна: `by_status.fetch("confirmed", 0)` перетворює будь-яку регресію типу
    # ключа на ТИХІ нулі у звіті замовника — `total` лишиться правильним, три інші
    # стануть 0, винятку не буде, CI зелений.
    it "counts each status correctly, and total as their sum" do
      # Скоуп звіту — `joins(wallet: { tree: :cluster })`, тож кластер мусить належати
      # ЦІЙ організації. `Tree.after_create` уже створює гаманець (ARCH.56) — беремо його.
      wallet = create(:tree, cluster: create(:cluster, organization: organization)).wallet
      create(:blockchain_transaction, wallet: wallet, status: :confirmed)
      create(:blockchain_transaction, wallet: wallet, status: :pending)
      create(:blockchain_transaction, wallet: wallet, status: :failed)
      create(:blockchain_transaction, wallet: wallet, status: :manual_review)

      get "/reports/financial_summary", headers: headers, as: :json

      tx = response.parsed_body.dig("data", "blockchain_transactions")
      expect(tx).to include("confirmed" => 1, "pending" => 1, "failed" => 1)
      # `total` рахує ВСІ статуси, не лише три названі — `manual_review` теж усередині.
      expect(tx["total"]).to eq(4)
    end

    # Протокольні цифри емісії приходили з субграфа; його знято зі зрізом W5 (DOC-T.131).
    it "carries no protocol-wide emission block" do
      get "/reports/financial_summary", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      expect(response.parsed_body["data"]).not_to have_key("network_emission")
    end

    # 🔴 [ARCH.90] Найважливіший пін цього фіксу: премія в звіті організації мусить
    # бути ЇЇ внеском, а не агрегатом платформи. Доти контролер кликав КЛАСОВУ
    # `NaasContract.total_insurance_premiums`, тож замовник бачив суму по ВСІХ
    # орендарях — саме ту pooled-величину, яку securities_review F8 називає
    # фактором Howey prong 2. Фікстура навмисно має ДРУГОГО орендаря з БІЛЬШОЮ
    # сумою: з одним тенантом «своє» і «все» збігаються, і приклад не здатен
    # виразити дефект (`04_06 §B.2` BP #21).
    it "scopes insurance premiums to the acting organization, never the whole platform" do
      create(:naas_contract, status: :active, organization: organization,
                             cluster: create(:cluster, organization: organization), total_service_fee: 600_000)

      other_org = create(:organization)
      create(:naas_contract, status: :active, organization: other_org,
                             cluster: create(:cluster, organization: other_org), total_service_fee: 4_000_000)

      get "/reports/financial_summary", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      # 600_000 × 5% = 30_000 — своє. Платформенне було б 230_000.
      expect(response.parsed_body.dig("data", "insurance_premiums_paid_usdc")).to eq(30_000)
    end

    it "returns a financial summary report as CSV" do
      get "/reports/financial_summary.csv", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/csv")

      rows = CSV.parse(response.body)
      expect(rows[0]).to eq([ "Financial Summary Report" ])
      expect(rows[1][0]).to eq("Organization")
      expect(rows[1][1]).to eq(organization.name)
      expect(rows[4]).to eq(%w[Metric Value])
      expect(rows[5][0]).to eq("Total Contracted")
    end

    it "labels the premium with its owner in the CSV response" do
      get "/reports/financial_summary.csv", headers: headers

      csv_text = response.body
      expect(csv_text).not_to include("Network Emission")
      # [ARCH.90] Премія живе в org-секції під власником у підписі.
      expect(csv_text).to include("Insurance Premiums Paid by This Organization (USDC)")
      expect(csv_text).not_to include("Total Premiums USDC")
    end

    it "returns a financial summary report as PDF" do
      get "/reports/financial_summary.pdf", headers: headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("application/pdf")
      expect(response.body).to start_with("%PDF")
    end

    # [ARCH.119] Третя вісь поруч із двома «вендор відмовив» контекстами: ноги немає
    # взагалі. Форма фолбеку тут ВЛАСНА (три ключі) і не збігається з дашбордним скаляром —
    # «симетричний лік» на обидва сайти був би хибним.
  end

  context "with format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
    end

    it "renders HTML for index" do
      get "/reports", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    it "renders HTML for carbon_absorption" do
      get "/reports/carbon_absorption", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    it "renders HTML for financial_summary" do
      get "/reports/financial_summary", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end
  end
end
