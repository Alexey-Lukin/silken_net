# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [DOC-T.131] П4 — розшивання (`01_03 §4`), коміт 2: leaf0 тижневого якоря більше не хешує грошових
# сум, тож три колонки компонентів знято, а `root_version` лишається однією версією — 1. `safety_assured`
# — названа підстава, не обхід: двокроковий танець стереже rolling-деплой із ЖИВИМИ даними, а canopy — у
# Фазі ∅ (`terraform/posture.auto.tfvars`: compute TERMINATED, база NEVER), на підйомі її перезасівають
# (шапка анкера, «ЦІНА»), production не деплоївся.
#
# 🔴 Гард — умова `05_04 §3`: склад полів кореня легально міняти лише до першого ПІДТВЕРДЖЕНОГО якоря.
# Тож міграція відмовляє, якщо в базі є якір не у `failed`: `confirmed` закриває вікно, а `pending` · `sent`
# · `manual_review` несуть корінь за старою формулою — resume-гілка `StateAnchorService#anchor_to_l1!`
# дослала б його on-chain.
#
# Відкат: образ, старіший за цей коміт, після `up` падає на INSERT — він пише колонки, яких уже немає.
# `down` повертає колонки NULL-абельними й без дефолту: рядки, створені після `up`, сум не мають, і нуль
# там був би вигаданим виміром.
class RemoveMoneySumsFromEthereumAnchors < ActiveRecord::Migration[8.1]
  FAILED = 3 # EthereumAnchor.statuses[:failed]; міграція не вантажить модель

  def up
    # Лічимо ПІД замком (прецедент `RemoveEsgRetiredBalanceFromWallets`): між підрахунком і
    # `DROP COLUMN` ніхто не створить якір, що пропав би з-під гарду.
    safety_assured { execute "LOCK TABLE ethereum_anchors IN ACCESS EXCLUSIVE MODE" }
    live = select_value("SELECT count(*) FROM ethereum_anchors WHERE status <> #{FAILED}").to_i
    if live.positive?
      raise "[DOC-T.131] #{live} якорів не у failed — формулу leaf0 не змінено. Confirmed закриває вікно " \
            "`05_04 §3` (зміна складу = нова версія кореня, нове подання); pending/sent/manual_review несуть " \
            "корінь за старою формулою — спершу розберись із ними."
    end

    safety_assured do
      remove_column :ethereum_anchors, :total_growth_points
      remove_column :ethereum_anchors, :total_sfc
      remove_column :ethereum_anchors, :total_scc_supply
    end
    change_column_default :ethereum_anchors, :root_version, from: 0, to: 1
  end

  def down
    change_column_default :ethereum_anchors, :root_version, from: 1, to: 0
    add_column :ethereum_anchors, :total_growth_points, :decimal, precision: 30, scale: 6
    add_column :ethereum_anchors, :total_sfc, :decimal, precision: 30, scale: 6
    add_column :ethereum_anchors, :total_scc_supply, :decimal, precision: 30, scale: 6
  end
end
