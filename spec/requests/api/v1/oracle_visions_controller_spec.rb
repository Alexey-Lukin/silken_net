# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# ⊕ [DOC-T.131 · W1, 2026-12-04] Прогноз емісії (`emission_forecast` — бали за 24 год, поділені на
# поріг конверсії `TokenomicsEvaluatorWorker.emission_threshold`, з покриттям і per-org кешем)
# знято разом із мінтом: його одиниця — монети, яких більше немає. Приклади розрахунку, BigDecimal-
# вузла й per-org ключа кешу — тег `pre-w1-cut-2026-12-04`. Лишаються прогнози й межа тенанта.
RSpec.describe Api::V1::OracleVisionsController, type: :request do
  let(:organization) { create(:organization) }
  let(:forester) { create(:user, :forester, organization: organization) }
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:subscriber) { create(:user, :subscriber, organization: organization) }
  let(:forester_headers) { { "Authorization" => "Bearer #{forester.generate_token_for(:api_access)}" } }
  let(:admin_headers) { { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" } }
  let(:subscriber_headers) { { "Authorization" => "Bearer #{subscriber.generate_token_for(:api_access)}" } }

  let!(:cluster) { create(:cluster, organization: organization) }

  describe "GET /oracle_visions" do
    context "when as JSON" do
      it "returns visions and no emission forecast for forester" do
        get "/oracle_visions", headers: forester_headers, as: :json
        expect(response).to have_http_status(:ok)

        body = response.parsed_body
        expect(body).to have_key("visions")
        expect(body).not_to have_key("emission_forecast")
      end

      it "returns visions for admin (who is also a forest_commander)" do
        get "/oracle_visions", headers: admin_headers, as: :json
        expect(response).to have_http_status(:ok)
      end
    end

    context "when as HTML" do
      it "renders the page without an expected-yield card" do
        get "/oracle_visions", headers: forester_headers

        expect(response).to have_http_status(:ok)
        expect(response.body).not_to include("Expected Yield")
      end
    end

    it "returns 403 for subscriber users" do
      get "/oracle_visions", headers: subscriber_headers, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "returns 401 without authentication" do
      get "/oracle_visions", as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  # TENANT-ISOLATION: visions must scope to the acting organization.
  describe "GET /oracle_visions — cross-tenant scoping" do
    let(:foreign_cluster) { create(:cluster, organization: create(:organization)) }

    it "does not surface AiInsight rows from another organization" do
      own_vision = create(:ai_insight, analyzable: create(:tree, cluster: cluster), target_date: 1.day.from_now)
      foreign_vision = create(:ai_insight, analyzable: create(:tree, cluster: foreign_cluster), target_date: 1.day.from_now)

      get "/oracle_visions", headers: forester_headers, as: :json
      expect(response).to have_http_status(:ok)

      ids = response.parsed_body["visions"].map { |v| v["id"] }
      expect(ids).to include(own_vision.id)
      expect(ids).not_to include(foreign_vision.id)
    end
  end
end
