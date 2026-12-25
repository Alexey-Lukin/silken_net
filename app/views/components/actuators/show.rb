# SPDX-License-Identifier: AGPL-3.0-or-later
module Actuators
  class Show < ApplicationComponent
    # @param commands [Array<ActuatorCommand>] найновіші накази, до стелі журналу
    # @param commands_total [Integer] скільки їх Є [UI.4]
    def initialize(actuator:, commands:, commands_total:)
      @actuator = actuator
      @commands = commands
      @commands_total = commands_total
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
            # `@commands` уже впорядковані `created_at DESC` контролером, тож
            # найновіша — перша; окремий запит із картки більше не летить.
            render Actuators::Card.new(actuator: @actuator, last_command: @commands.first)
          end

          # Реєстр команд
          div(class: "lg:col-span-2 space-y-4") do
            panel_heading(t(".log_title"), @commands.size, @commands_total)
            render_command_table
          end
        end
      end
    end

    private

    def render_command_table
      # [UI.3] SR-анонс термінальних станів (присуд 2026-08-20: confirmed/failed,
      # polite). Broadcast замінює САМ фрейм — aria-live на ньому гинув би разом
      # із вузлом, тож регіон живе ПОЗА фреймами й існує в DOM до першої зміни.
      # Тексти зібрані сторінкою в локалі ГЛЯДАЧА (Show рендериться в запиті);
      # заглушка броадкасту лишається locale-вільною, подія — turbo:frame-load.
      div(
        data: {
          controller: "command-announcer",
          command_announcer_terminal_value: ActuatorCommand::TERMINAL_STATUSES.to_json,
          command_announcer_messages_value: announcer_messages.to_json,
          action: "turbo:frame-load->command-announcer#announce"
        }
      ) do
        div(
          role: "status", aria_live: "polite", class: "sr-only",
          data: { command_announcer_target: "region" }
        )
        render_command_table_inner
      end
    end

    # Слово статусу — з ГОТОВОГО дому міток бейджа (нового авторингу нуль);
    # `id: "%{id}"` повертає плейсхолдер у рядок — його підставляє JS у момент
    # анонсу, бо в мить рендера сторінки id команди ще невідомий.
    def announcer_messages
      ActuatorCommand::TERMINAL_STATUSES.index_with do |status|
        t(".announcer_template", id: "%{id}",
                                 status: t("actuators.command_status_badge.#{status}"))
      end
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
              tr(class: "hover:bg-gaia-surface-sunken") do
                td(class: "p-4 text-gaia-text-subtle", data_label: t(".columns.id")) { "##{cmd.id}" }
                td(class: "p-4 text-gaia-text", data_label: t(".columns.operator")) { operator_name(cmd.user) }
                td(class: "p-4 font-bold text-gaia-text-strong", data_label: t(".columns.payload")) { cmd.command_payload }
                td(class: "p-4", data_label: t(".columns.status")) do
                  render Actuators::CommandStatusFrame.new(command: cmd)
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
