# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# @label Status Badge
# @display bg_color "#000"
class StatusBadgePreview < Lookbook::Preview
  # @label All AASM States
  # @notes Shows every predefined status badge variant mapped to semantic color tokens.
  def all_states
    render_with_template(template: "status_badge_preview/all_states")
  end

  # ⊕ [DOC-T.131 · W1] Сценарій «Transaction States» (життєвий цикл `BlockchainTransaction`) знято разом
  # із моделлю.

  # @label Interactive
  # @param status select :status_names
  def interactive(status: "pending")
    render Views::Shared::UI::StatusBadge.new(status: status)
  end

  private

  # Перелік — з реєстру: рукописний показував стани, яких у ньому немає, і не знав `manual_review`.
  def status_names = Views::Shared::UI::StatusBadge::STYLES.keys
end
