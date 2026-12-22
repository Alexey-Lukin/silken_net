# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Reports, dashboard, and settings API" do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:token) { admin.generate_token_for(:api_access) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree_family) { create(:tree_family) }

  # ---------------------------------------------------------------------------
  # ReportsController
  # ---------------------------------------------------------------------------
  describe "Reports API" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }

    it "GET /reports returns summary data" do
      get "/reports",
          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["organization"]).to eq(organization.name)
      expect(json["summary"]).to be_present
    end

    # ⊕ [DOC-T.131 · W1] Звіт «carbon absorption» (сума балів гаманців) знято разом із маршрутом.
  end

  # ---------------------------------------------------------------------------
  # DashboardController
  # ---------------------------------------------------------------------------
  describe "Dashboard API" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family, status: :active) }

    it "GET /dashboard returns aggregated stats" do
      get "/dashboard",
          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["trees"]).to include("total", "active", "health_avg")
      expect(json).not_to have_key("economy")
      expect(json["security"]).to include("active_alerts")
      # [ARCH.84/ARCH.99] Без `status`: за LDO 3.3 В шина VDDA про запас енергії
      # мовчить, крім холодного dropout, тож вердикт на ній — фабрикація.
      expect(json["energy"]).to include("avg_voltage")
      expect(json["energy"]).not_to include("status")
    end
  end

  # ---------------------------------------------------------------------------
  # SettingsController
  # ---------------------------------------------------------------------------
  describe "Settings API" do
    it "GET /settings returns organization config" do
      get "/settings",
          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["organization"]["name"]).to eq(organization.name)
      expect(json["organization"]["billing_email"]).to eq(organization.billing_email)
    end

    it "PATCH /settings updates organization" do
      patch "/settings",
            params: { organization: { name: "Updated Forest Corp", billing_email: "new@forest.org" } },
            headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      organization.reload
      expect(organization.name).to eq("Updated Forest Corp")
      expect(organization.billing_email).to eq("new@forest.org")
    end

    it "returns 403 for non-admin users" do
      subscriber = create(:user, :subscriber, organization: organization)
      inv_token = subscriber.generate_token_for(:api_access)

      get "/settings",
          headers: { "Authorization" => "Bearer #{inv_token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:forbidden)
    end
  end

  # ---------------------------------------------------------------------------
  # NotificationsController
  # ---------------------------------------------------------------------------
  describe "Notifications API" do
    it "GET /notifications/settings returns channels" do
      get "/notifications/settings",
          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["channels"]).to include("email", "push_token")
    end
  end

  # ---------------------------------------------------------------------------
  # SystemHealthController
  # ---------------------------------------------------------------------------
  describe "System Health API" do
    it "GET /system_health returns health status" do
      get "/system_health",
          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/json" }

      expect(response).to have_http_status(:ok)
      json = response.parsed_body
      expect(json["checked_at"]).to be_present
      expect(json["database"]["connected"]).to be true
      expect(json["sidekiq"]).to be_present
    end
  end
end
