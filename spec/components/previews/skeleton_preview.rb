# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# @label Skeleton
# @display bg_color "#000"
class SkeletonPreview < Lookbook::Preview
  # @label Lines (Default)
  # @notes Bones only — the box comes from the owner (today the wrapper around the chronicle frame). The caller declares the height via `lines:`.
  # @param lines range { min: 1, max: 12, step: 1 }
  def default(lines: 3)
    render Views::Shared::UI::Skeleton.new(lines: lines.to_i)
  end

  # ⊕ [DOC-T.131 · W1] Прев'ю `balance` і `in_panel` (форма й коробка гаманця) знято разом із гаманцем.
end
