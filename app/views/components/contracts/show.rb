# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Contracts
  class Show < ApplicationComponent
    # ⊕ [DOC-T.131 · W1] Емісію кластера в герої й леджер емісії (ARCH.103) знято разом із мінтом.
    def initialize(contract:)
      @contract = contract
    end

    def view_template
      div(class: "space-y-8") do
        render_hero_section

        div(class: "grid grid-cols-1 lg:grid-cols-2 gap-8") do
          render_backing_asset_panel
          render_legal_vault
        end
      end
    end

    private

    def render_hero_section
      div(class: "p-10 border border-gaia-border bg-gaia-surface relative overflow-hidden") do
         div(class: "absolute top-0 right-0 p-4 text-[100px] font-bold text-emerald-900/5 select-none", aria_hidden: "true") { t(".decoration") }

         div do
           p(class: "text-tiny uppercase tracking-[0.4em] text-gaia-text-muted mb-2") { t(".identity") }
           h2(class: "text-5xl font-extralight text-gaia-text-strong tracking-tighter") { t(".title", id: @contract.id, sector: @contract.cluster&.name&.upcase) }
           p(class: "mt-2 text-xs font-mono text-gaia-text-muted") { t(".organization", name: @contract.organization&.name) }
           # Сире значення enum'а, інтерпольоване в ПЕРЕКЛАДЕНЕ речення, — найгірший
           # підвид класу (`04_04 §12.14`): фраза виглядає локалізованою, тож при
           # вичитці її пропускають. Мітку резолвить єдиний дім деривації.
           p(class: "mt-1 text-xs font-mono text-gaia-text-muted") { t(".status", value: Views::Shared::UI::StatusBadge.label(@contract.status).upcase) }
           p(class: "mt-1 text-xs font-mono text-gaia-text-muted") { t(".period", start: @contract.start_date&.strftime("%d.%m.%Y"), end: @contract.end_date&.strftime("%d.%m.%Y")) }
           p(class: "mt-1 text-xs font-mono text-gaia-text-muted") { t(".total_service_fee", amount: @contract.total_service_fee) }
         end
      end
    end

    def render_backing_asset_panel
      cluster = @contract.cluster
      return unless cluster

      # [ARCH.84] Тут доти стояв `health = cluster.health_index || 0`, і на невиміряному
      # кластері панель ЗАСТАВИ друкувала «0%» червоним пульсуючим — тобто вигадане
      # число під виглядом виміру, ще й у найгучнішій формі.
      #
      # 🔴 Але й тиха нейтральна комірка була б дефектом, лише протилежним: порожнеча —
      # це «не виміряно», а не «здорово» (`00_01 §1.1` — тиша, оголошена процвітанням).
      # Тому станів три, і третій — власний: не тривога (її підстава — вимір) і не норма.
      measured = !cluster.health_index.nil?

      div(class: "p-6 border border-gaia-border bg-gaia-surface") do
        h3(class: "text-tiny uppercase tracking-widest text-gaia-text-muted mb-6") { t(".backing.title") }
        div(class: "space-y-4") do
          metric_row(t(".backing.vitality"),
                     measured_percent(cluster.health_index),
                     alert: measured && cluster.health_index < 0.7,
                     unmeasured: !measured)
          metric_row(t(".backing.active_soldiers"), cluster.total_active_trees)
          threats = cluster.active_threats? # один читок: предикат б'є в БД (див. `Clusters::Item`)
          metric_row(t(".backing.threat_status"), threats ? t(".backing.danger") : t(".backing.nominal"), alert: threats)
        end
      end
    end

    # [ARCH.84] Три стани, не два: `alert` = виміряно й погано · `unmeasured` = виміру
    # не було · решта = виміряно й нормально. Пульсацію свідомо НЕ віддано третьому —
    # вона стверджує деградацію, а її підстава тут відсутня.
    def metric_row(label, value, alert: false, unmeasured: false)
      div(class: "flex justify-between border-b border-gaia-border pb-2") do
        span(class: "text-tiny text-gaia-text-muted uppercase") { label }
        span(class: tokens("font-mono text-sm",
                           "text-status-danger-accent": alert,
                           "text-status-warning-accent": unmeasured,
                           "text-gaia-text-strong": !alert && !unmeasured)) { value }
      end
    end

    def render_legal_vault
      div(class: "p-6 border border-gaia-border bg-gaia-surface-sunken") do
        h3(class: "text-tiny uppercase tracking-widest text-gaia-text-muted mb-4") { t(".legal.title") }
        # [UI.17] Тут безумовно стояло «Verified by Silken Net Oracle. Emission
        # indexed to verified homeostasis.» — заява про ДВІ величини, жодна з
        # яких її не підтримує: `emitted_tokens` була колонкою без писача
        # (ARCH.103, структурно завжди 0.0; нині знята зі схеми), а
        # `health_index` має власну гілку «not measured» за двадцять рядків
        # вище. ⚖️ Присуд founder
        # 2026-08-19: зняти зараз, а формулювання юридичної панелі — окремим
        # residual'ом у §07, бо це єдиний сайт класу, де текст може мати
        # ДОГОВІРНУ вагу, і тоді його відсутність безпечніша за перефразування.
        if @contract.cancellation_terms.present?
          div(class: "space-y-2 pt-3 border-t border-gaia-border") do
            h4(class: "text-mini uppercase tracking-widest text-gaia-text-subtle mb-2") { t(".legal.cancellation_title") }
            # [ARCH.84] «0%» комісії за дострокове розірвання — ЗАКОННА умова
            # договору, тож підстановка робила «умови не задано» невідрізнимим
            # від «розірвання безкоштовне», і саме в панелі LEGAL VAULT. Чесний
            # сусід стоїть двома рядками нижче (`min_days_before_exit || "—"`).
            # Грошовий двійник (`NaasContract#calculate_early_exit_fee`) знято
            # цілком [BIZ.22, ⚖️ 2026-08-30 — Опція 1 MSA]: рендер тут читає
            # ЗАПИС, тож історичні контракти показують свою умову як дані.
            term_row(t(".legal.early_exit_fee"),
                     if @contract.early_exit_fee_percent
                       t(".legal.early_exit_value", value: @contract.early_exit_fee_percent)
                     else
                       "—"
                     end)
            term_row(t(".legal.min_days"), @contract.min_days_before_exit || "—")
          end
        end
      end
    end

    def term_row(label, value)
      div(class: "flex justify-between text-tiny font-mono") do
        span(class: "text-gaia-text-muted") { label }
        span(class: "text-gaia-text-strong") { value.to_s }
      end
    end
  end
end
