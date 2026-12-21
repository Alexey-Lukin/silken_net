# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class OrganizationBlueprint < Blueprinter::Base
  identifier :id

  view :index do
    fields :name, :created_at
    field(:total_clusters) { |org| org.total_clusters }
    # ⊕ [ARCH.123] `total_contracted` знято разом із договором NaaS (⚖️ founder 2026-12-20).
  end

  view :show do
    fields :name, :billing_email, :data_region, :created_at
  end
end
