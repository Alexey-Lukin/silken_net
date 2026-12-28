# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Trees
  class Index < ApplicationComponent
    def initialize(cluster:, trees:, pagy: nil)
      @cluster = cluster
      @trees = trees
      @pagy = pagy
    end

    def view_template
      div(class: "space-y-8") do
        render_header

        # Масова сітка солдатів
        div(class: "grid grid-cols-2 lg:grid-cols-4 xl:grid-cols-6 2xl:grid-cols-8 gap-4") do
          @trees.each do |tree|
            render_soldier_node(tree)
          end
        end

        if @pagy
          render Views::Shared::UI::Pagination.new(
            pagy: @pagy,
            url_helper: ->(page:) { cluster_trees_path(@cluster, page: page) }
          )
        end
      end
    end

    private

    def render_header
      div(class: "flex flex-col sm:flex-row sm:justify-between sm:items-end gap-4 mb-6 border-b border-gaia-border pb-6") do
        div do
          h3(class: "text-tiny uppercase tracking-[0.5em] text-gaia-text-muted") { t(".eyebrow") }
          h2(class: "text-3xl font-extralight text-gaia-text mt-1") { @cluster.name }
        end

        div(class: "flex gap-8 text-right font-mono text-tiny") do
          header_stat(t(".header_population"), @pagy&.count || @trees.size, t(".header_population_unit"))
          header_stat(t(".header_operational"), @cluster.active_trees_count, t(".header_operational_unit"))
        end
      end
    end

    def header_stat(label, value, unit, danger: false)
      div do
        p(class: "text-gaia-text-muted uppercase mb-1") { label }
        span(class: tokens("text-lg", "text-status-danger-text": danger, "text-gaia-text-strong": !danger)) { value.to_s }
        span(class: "ml-1 text-gaia-text-subtle") { unit }
      end
    end

    def render_soldier_node(tree)
      voltage = tree.supply_voltage_mv

      a(
        href: tree_path(tree),
        class: "group relative p-3 border border-gaia-border-strong bg-gaia-surface hover:border-gaia-primary transition-all duration-300"
      ) do
        # DID та Статус
        div(class: "flex justify-between items-start gap-2 mb-3") do
          div(class: "min-w-0 flex flex-wrap items-center gap-1") do
            span(class: "text-mini font-mono text-gaia-text-subtle group-hover:text-gaia-text") { tree.did.last(6) }
            render Views::Shared::UI::StatusBadge.new(status: tree.status)
          end
          # `shrink-0`: бейдж не переноситься, і тісна плитка стискала б до нуля саме лампу, тобто загрозу й тишу.
          div(class: tokens("h-1.5 w-1.5 shrink-0 rounded-full", tree_status_led(tree)))
        end
        p(class: "mb-3 text-micro text-status-warning-text font-mono") { t(".heard_unregistered") } if tree.heard_unregistered?

        # ⛔ [ARCH.99] Смуги «заряду» тут немає: вона рахувала відсоток від мВ VDDA —
        # шини MCU, що за LDO 3.3 В про запас енергії мовчить, крім холодного dropout
        # (`03_01 §1.4`). Лишається сама напруга: чесна діагностика просідання.
        # Стан енергії читається з LED вище — тиша, а не вигадана шкала.
        div(class: "flex justify-between text-micro uppercase text-gaia-text font-mono") do
          span { t(".supply_voltage") }
          # [ARCH.84] `measured_value`, а не інтерполяція: доти дерево, яке ніколи
          # не виходило в ефір, друкувало тут «0mV» — браунаут-грейд показник —
          # просто під LED, що чесно показує тишу. Дві відповіді на одну величину
          # в одному рядку; `trees/show` для неї ж уже казав «не виміряно».
          span { measured_value(voltage, "mV", space: false) }
        end

        # Hover overlay зі стресом
        div(class: "absolute inset-0 bg-gaia-primary/10 opacity-0 group-hover:opacity-100 transition-opacity pointer-events-none")
      end
    end

    # [ARCH.99] Поріг тиші приходить із моделі (`Tree#fresh_signal?`) — доти тут
    # стояла рукописна копія «24 години», тобто друга відповідь на те саме питання.
    def tree_status_led(tree)
      # 🔴 [UI.1, 2026-08-19] `bg-status-danger` тут був ПАСТЕЛЬНИМ ФОНОМ БЕЙДЖА
      # (#fee2e2) у ролі сигнальної крапки: **1.17–1.22 світла / 1.92–2.02 темна**
      # при барі 1.4.11 = 3:1, тобто найгучніший стан флоту був найблідішою
      # крапкою в ОБОХ темах. Від цієї самої помилки застерігає сусід
      # (`clusters/show.rb` — «крапці потрібен насичений колір»), і там її не
      # зробили. `-accent` дає 4.63–5.39. Тінь — hex-двійник акценту (лінтер
      # named-кольори в дужках бачить із 2026-08-19, тож `red` тут пішов).
      return "bg-status-danger-accent animate-pulse shadow-[0_0_8px_#ef4444]" if tree.under_threat?
      return "bg-gaia-text-subtle" unless tree.fresh_signal?
      "bg-gaia-primary-strong shadow-[0_0_8px_#10b981]"
    end
  end
end
