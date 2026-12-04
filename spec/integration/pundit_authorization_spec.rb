# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Pundit authorization integration" do
  let(:organization) { create(:organization) }
  let(:other_org) { create(:organization) }

  let(:subscriber) { create(:user, :subscriber, organization: organization) }
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:super_admin) { create(:user, :super_admin) }

  let(:subscriber_headers) { { "Authorization" => "Bearer #{subscriber.generate_token_for(:api_access)}" } }
  let(:admin_headers) { { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" } }
  let(:super_admin_headers) { { "Authorization" => "Bearer #{super_admin.generate_token_for(:api_access)}" } }

  before do
    silence_broadcasts!(:tree_map)
  end

  describe "GET /users" do
    it "returns 403 for subscribers (not admin)" do
      get "/users", headers: subscriber_headers, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "returns 200 for admin" do
      get "/users", headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)
    end
  end

  describe "GET /users/me" do
    it "returns 200 for any authenticated user" do
      get "/users/me", headers: subscriber_headers, as: :json
      expect(response).to have_http_status(:ok)
    end
  end

  # ⊕ [DOC-T.131 · W1] `GET /wallets` (Pundit-скоуп гаманців) знято разом із гаманцем.
end
