# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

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
      expect(body["summary"]).to include("monitored_trees", "health_score")
      # ⊕ [DOC-T.131 · W1] Бали гаманців і звіт «carbon absorption» знято разом із гаманцем.
      expect(body["summary"]).not_to have_key("total_carbon_points")
      # ⊕ [ARCH.123] Договірну суму й список звітів знято разом із договором NaaS.
      expect(body["summary"]).not_to have_key("total_contracted")
      expect(body).not_to have_key("available_reports")
    end
  end

  # ⊕ [DOC-T.131 · W1] Маршрут знято разом зі звітом (сума балів гаманців).
  describe "GET /reports/carbon_absorption" do
    it "is no longer routed" do
      get "/reports/carbon_absorption", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  # ⊕ [ARCH.123] Звіт знято разом із договором NaaS (⚖️ 2026-12-20): він складався лише з
  # договірних рядків. Пін тримає всі три формати, бо CSV і PDF мали власні гілки.
  describe "GET /reports/financial_summary" do
    %w[json csv pdf].each do |fmt|
      it "is no longer routed (.#{fmt})" do
        get "/reports/financial_summary.#{fmt}", headers: headers
        expect(response).to have_http_status(:not_found)
      end
    end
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

    # Звіт іде замовникові: «чисто» про фонд, якого ніхто не чує, — вирок без жодного свідчення.
    it "does not call a fund clear when none of its sectors can be heard, and says how many can" do
      silent = create(:cluster, organization: organization)
      create(:tree, cluster: silent, last_seen_at: nil)

      get "/reports", headers: html_headers
      expect(response.body).to include("Threat Level: NO SIGNAL")

      create(:tree, cluster: create(:cluster, organization: organization), last_seen_at: 1.hour.ago)
      get "/reports", headers: html_headers
      expect(response.body).to include("Threat Level: NO CRITICAL THREATS heard 1 of 2")
    end

    # Зі знятого й загиблого дерева свідчень немає: картка мусить казати те саме, що рядки кластерів і дашборд.
    it "counts under «Monitored Trees» only the trees still standing watch" do
      cluster = create(:cluster, organization: organization)
      create(:tree, cluster: cluster)
      create(:tree, cluster: cluster, status: :removed)
      create(:tree, cluster: cluster, status: :deceased)

      get "/reports", headers: html_headers

      expect(response.body).to include("Monitored Trees: 1 Trees")
    end
  end
end
