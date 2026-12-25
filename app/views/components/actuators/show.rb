# SPDX-License-Identifier: AGPL-3.0-or-later
module Actuators
  class Show < ApplicationComponent
    # @param commands [Enumerable<ActuatorCommand>] сторінка журналу, найновіші — перші
    # @param last_command [ActuatorCommand, nil] найновіший наказ пристрою, хоч яку сторінку журналу відкрито
    def initialize(actuator:, commands:, pagy:, last_command:)
      @actuator = actuator
      @commands = commands
      @pagy = pagy
      @last_command = last_command
    end

    def view_template
      # [UI.4] Стрім вузький навмисно: сторінка показує команди ОДНОГО актуатора,
      # тож `[actuator, :commands]`, а не голий `Organization` — ширший стрім був
      # би зайвою адресною книгою, і саме на цій осі UI.4 знайшов крос-тенант-витік
      # («global_events» ніс страхові виплати всіх організацій).
      turbo_stream_from @actuator, :commands, catch_up: true

      div(class: "space-y-10") do
        div(class: "grid grid-cols-1 lg:grid-cols-3 gap-8") do
          # Головна картка стану
          div(class: "lg:col-span-1") do
            render Actuators::Card.new(actuator: @actuator, last_command: @last_command)
          end

          # Реєстр команд
          div(class: "lg:col-span-2 space-y-4") do
            panel_heading(t(".log_title"), @pagy.in, @pagy.count)
            render_command_table
            render Views::Shared::UI::Pagination.new(pagy: @pagy, url_helper: ->(page:) { actuator_path(@actuator, page: page) })
          end
        end
      end
    end

    private

    # [UI.3] SR-анонс кінця наказу (⚖️ 2026-08-20: confirmed/failed, polite). Регіон мусить бути в DOM до першої зміни, і
    # порожній — ПЕРЕД рядками: морф іде згори, тож старе слово він стирає раніше, ніж рядки кажуть нові.
    def render_command_table
      div(data: { controller: "command-announcer", action: "turbo:before-morph-element->command-announcer#announce" }) do
        div(role: "status", aria_live: "polite", class: "sr-only", data: { command_announcer_target: "region" })
        render_command_table_inner
      end
    end

    # Слово про кінець несе сам рядок, мовою глядача; у наказу, що триває, його немає.
    def announcement(cmd)
      return unless ActuatorCommand::TERMINAL_STATUSES.include?(cmd.status)

      t(".announcer_template", id: cmd.id, status: Actuators::CommandStatusBadge.label(cmd.status))
    end

    def command_moment(moment)
      moment_label(moment, zone: @actuator.gateway&.cluster&.time_zone, seconds: true) || t(".not_executed")
    end

    def render_command_table_inner
      div(class: "border border-gaia-border bg-gaia-surface md:overflow-x-auto w-full") do
        table(class: "gaia-responsive-table w-full text-left font-mono text-tiny", role: "table") do
          thead(class: "bg-gaia-surface-sunken text-gaia-text-subtle uppercase text-micro tracking-widest") do
            tr do
              th(scope: "col", class: "p-4") { t(".columns.id") }
              th(scope: "col", class: "p-4") { t(".columns.operator") }
              th(scope: "col", class: "p-4") { t(".columns.payload") }
              th(scope: "col", class: "p-4") { t(".columns.status") }
              th(scope: "col", class: "p-4 text-right") { t(".columns.executed_at") }
              # [I18N.1] Кінець дії — окрема колонка: `executed_at` ставиться в
              # `acknowledge` (мітка «Початок» — виправлено 2026-07-27), а без
              # `completed_at` оператор бачив СТАРТ і не мав де побачити кінець —
              # «триває» і «завершилось» зливались, як `acknowledged`≡`confirmed`.
              th(scope: "col", class: "p-4 text-right") { t(".columns.completed_at") }
            end
          end
          tbody(class: "divide-y divide-gaia-border") do
            @commands.each do |cmd|
              # За `id` морф упізнає рядок, коли журнал зсувається: без нього новий наказ сів би в рядок попереднього.
              tr(id: dom_id(cmd), class: "hover:bg-gaia-surface-sunken", data: { announcement: announcement(cmd) }) do
                td(class: "p-4 text-gaia-text-subtle", data_label: t(".columns.id")) { "##{cmd.id}" }
                td(class: "p-4 text-gaia-text", data_label: t(".columns.operator")) { operator_name(cmd.user) }
                td(class: "p-4 font-bold text-gaia-text-strong", data_label: t(".columns.payload")) { cmd.command_payload }
                td(class: "p-4", data_label: t(".columns.status")) do
                  render Actuators::CommandStatusBadge.new(command: cmd)
                end
                td(class: "p-4 text-right text-gaia-text-muted", data_label: t(".columns.executed_at")) { command_moment(cmd.executed_at) }
                td(class: "p-4 text-right text-gaia-text-muted", data_label: t(".columns.completed_at")) { command_moment(cmd.completed_at) }
              end
            end
          end
        end
      end
    end

    # «Система» — лише наказ, за яким людини немає (аварійний протокол, сторож актуатора). Людина без імені — стертий
    # акаунт, і наказ лишається її.
    def operator_name(user)
      return t(".system_operator") if user.nil?

      user.first_name || t("trees.chronicle.templates.maintenance.unknown_technician")
    end
  end
end
