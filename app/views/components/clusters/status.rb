# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Clusters
  # Вирок сектора — один на картку списку і сторінку. Третій стан окремий: «загроз немає» про сектор, якого не чути, не
  # каже нічого, а доти саме так і виглядав монтаж, що не запрацював.
  class Status < ApplicationComponent
    # @param threats [Boolean] критична активна тривога (`Cluster#active_threats?`)
    # @param heard [Boolean] чи чути сектор зараз (`Cluster.heard`); без дефолту — забута проводка видала б німий за спокійний
    def initialize(threats:, heard:)
      @threats = threats
      @heard = heard
    end

    def view_template
      lamp, verdict =
        if @threats then [ "bg-status-danger-accent animate-pulse", t(".threat_detected") ]
        elsif @heard then [ "bg-gaia-primary-strong", t(".no_critical_threats") ]
        else [ "bg-status-neutral-accent", t(".no_signal") ]
        end

      div(class: "flex items-center gap-3") do
        div(class: tokens("h-2 w-2 shrink-0 rounded-full", lamp), aria_hidden: "true")
        span(class: "text-tiny font-mono text-gaia-text-subtle uppercase") { verdict }
      end
    end
  end
end
