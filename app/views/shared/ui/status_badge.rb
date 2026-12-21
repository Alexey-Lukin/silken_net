# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Views
  module Shared
    module UI
      class StatusBadge < ApplicationComponent
        STYLES = {
          # Стани тижневого якоря (`EthereumAnchor`; AASM грошової транзакції знято зрізом W1)
          "pending"      => "bg-status-warning text-status-warning-text",
          # 🔴 [UI.3, 2026-08-19] `animate-pulse` ЗНЯТО з трьох станів — і не через
          # контраст (він теж падав), а тому, що пульс був ЄДИНИМ, чим ці стани
          # відрізнялись від `pending`. Глобальне правило `prefers-reduced-motion`
          # ставить `animation-duration: 0.01ms !important`, тож для цієї когорти
          # анімації НЕМА — і чотири записи ставали байтово однаковими: `pending`,
          # `processing`, `manual_review`, `updating`. Три з них — стани грошової
          # транзакції, і серед них `manual_review`, тобто double-spend guard
          # (кошти заблоковані, потрібна людина) виглядав як рутинний `pending`.
          # Це рівно той дефект, який цей файл уже вилікував рядком нижче
          # (`cancelled` ⊥ `draft`), лише на грошовому шляху й на ЧОТИРЬОХ членах.
          # ⊕ Друга половина ціни: пульс — це opacity на вузлі З ТЕКСТОМ, тож у
          # западині підпис ішов з 6.37 до 2.26 при барі 4.5 (виміряно 2026-08-18).
          # Дискримінатори статичні й безкольорові — родина `line-through` нижче.
          "processing"   => "bg-status-warning text-status-warning-text italic",
          "sent"         => "bg-status-info text-status-info-text",
          "confirmed"    => "bg-status-success text-status-success-text",
          "failed"       => "bg-status-danger text-status-danger-text",
          # `outline`, а НЕ `ring` — і це не стилістика, а вимір, куплений
          # adversarial-проходом 2026-08-19. `ring-*` у Tailwind реалізовано через
          # `--tw-ring-shadow`, тобто `box-shadow`, а CSS Color Adjust L1 у режимі
          # `forced-colors` примусово ставить `box-shadow: none`. Отже для тієї
          # когорти дискримінатор ЗНИКАВ, і `manual_review` знову зливався з
          # `pending` — рівно той колапс, проти якого написано сусідній коментар,
          # і саме на грошовому стані. `outline` у forced-colors зберігається
          # (перефарбовується в системний колір), як і `font-style`/`text-decoration`,
          # тобто `italic` і `line-through` вище стійкі, а `ring` був єдиним ні.
          # ⛔ Не повертати `ring` як носій сенсу: `outline` не впливає на розкладку
          # (малюється поза боксом), тож ціна заміни нульова.
          # Колір — власний текстовий колір бейджа (6.37 / 7.28), не червоний:
          # `--status-danger-accent` на цьому фоні дає 2.41 у темній, тобто
          # провалив би 1.4.11.
          "manual_review" => "bg-status-warning text-status-warning-text outline-2 outline-offset-1 outline-current",
          # Спільний «здоровий» стан доменів (Tree · Gateway · Actuator; ParametricInsurance знято
          # зрізом W3, NaasContract — ARCH.123, лишається для історичних рядків `audit_logs`) — усі кажуть цим словом «усе гаразд».
          # Доти запис належав `EwsAlert` і означав ПРОТИЛЕЖНЕ (відкрита тривога =
          # погано), тож здорове дерево дістало б червоне. Носія тієї колізії немає:
          # `EwsAlert#status` як показане СЛОВО зник разом з `Alerts::Badge`, а решта
          # його UI ходить булевими предикатами (`status_resolved?`).
          "active"       => "bg-status-success text-status-success-text",
          # Стани знятого договору NaaS (ARCH.123) — лишаються для переходів в історичних `audit_logs`
          "draft"        => "bg-status-neutral text-status-neutral-text",
          "fulfilled"    => "bg-status-success text-status-success-text",
          # 🔴 [UI.3] Доти тут стояла `opacity-50` — і вона була ЄДИНИМ, що
          # відрізняло «cancelled» від «draft», ціною 6.87:1 → **2.25:1** у
          # світлій темі й 5.81:1 → 2.37:1 у темній (поріг 4.5:1 для `text-tiny`).
          # `line-through` бере ту саму роль із сусіднього рядка цієї ж мапи
          # (`deceased`), розрізняє стани БЕЗ кольору взагалі й контрасту не
          # чіпає — тобто дискримінатор став сильнішим, а не слабшим.
          "cancelled"    => "bg-status-neutral text-status-neutral-text line-through",
          # AASM: Gateway states
          "idle"         => "bg-status-neutral text-status-neutral-text",
          "updating"     => "bg-status-warning text-status-warning-text italic",
          "maintenance"  => "bg-status-info text-status-info-text",
          "faulty"       => "bg-status-danger text-status-danger-text",
          # AASM: Tree states
          "dormant"      => "bg-status-warning text-status-warning-text",
          "removed"      => "bg-status-neutral text-status-neutral-text line-through",
          "deceased"     => "bg-status-danger text-status-danger-text line-through",
          # AASM: Actuator states
          "offline"            => "bg-status-neutral text-status-neutral-text",
          "maintenance_needed" => "bg-status-warning text-status-warning-text"
        }.freeze

        DEFAULT_STYLE = "bg-status-neutral text-status-neutral-text"

        SCOPE = "ui.status"

        # ОДНА деривація ключа на застосунок (`04_04 §12.14`). Поверхня, якій
        # потрібна мітка БЕЗ бейджа (рядок таблиці деталей, матриця стану
        # актуатора), кличе цей метод, а не будує `"ui.status.#{value}"` сама:
        # друга деривація означає, що друкарська помилка в одній із них лишається
        # зеленою назавжди — обидві сторони «present» для будь-якого parity-гейта.
        # Fail-open на сирому значенні свідомий: новий AASM-стан має рендеритись
        # рівно, ще до того як мітка доїде в локалі.
        def self.label(status)
          value = status.to_s
          I18n.t("#{SCOPE}.#{value}", default: value)
        end

        def initialize(status:, id: nil, **attrs)
          @status = status.to_s
          @id = id
          @extra_class = attrs[:class]
        end

        def view_template
          style = STYLES.fetch(@status, DEFAULT_STYLE)
          label = self.class.label(@status)

          span(
            id: @id,
            role: "status",
            aria_label: t("ui.status.aria_label", status: label),
            class: tokens(badge_classes, style, @extra_class)
          ) { label }
        end

        private

        def badge_classes
          "px-2 py-0.5 rounded text-tiny font-bold uppercase tracking-widest"
        end
      end
    end
  end
end
