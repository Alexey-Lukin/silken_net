# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Clusters
  class Grid < ApplicationComponent
    # @param heard_ids [Array<Integer>] кого з них чути зараз (`Cluster.heard`) — один запит на сторінку, не EXISTS на картку
    def initialize(clusters:, pagy:, heard_ids:)
      @clusters = clusters
      @pagy = pagy
      @heard_ids = heard_ids
    end

    def view_template
      if @clusters.any?
        div(class: "grid grid-cols-1 lg:grid-cols-2 xl:grid-cols-3 gap-6") do
          @clusters.each do |cluster|
            render Clusters::Item.new(cluster: cluster, heard: @heard_ids.include?(cluster.id))
          end
        end

        render Views::Shared::UI::Pagination.new(
          pagy: @pagy,
          url_helper: ->(page:) { clusters_path(page: page) }
        )
      else
        render_empty_state
      end
    end

    private

    def render_empty_state
      render Views::Shared::UI::EmptyState.new(
        title: t(".empty_title"),
        icon: "◎",
        description: t(".empty_description")
      )
    end
  end
end
