# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Views::Shared::UI::Skeleton do
  def bones(html) = html.scan("animate-pulse").length

  describe "коробка — не його" do
    # 🔴 Доти тут стояв пін «wraps in a container with design system border and
    # surface background» — тобто спека ЦЕМЕНТУВАЛА власну картку скелетона, яка й
    # не збігалась ні з одним вмістом (Δh до +171, `spec/features/skeleton_box_spec.rb`).
    # Носія перенесено на протилежне: хром дає власник (після W1 — обгортка фрейма хроніки;
    # власні `PANEL` гаманця й транзакції знято разом із ними).
    it "renders no border, surface or padding of its own" do
      container = render_component(lines: 3)[/<div[^>]*role="status"[^>]*>/]

      expect(container).not_to match(/\b(border|bg-|p-\d|px-|py-|shadow)/)
    end

    it "accepts extra classes from the caller" do
      expect(render_component(class: "mt-8")).to include("mt-8")
    end
  end

  describe "кістка" do
    it "is capped at the container width, so a fixed-width bone never overflows a narrow column" do
      expect(render_component(lines: 4).scan(/class="([^"]*animate-pulse[^"]*)"/).flatten)
        .to all(include("max-w-full"))
    end
  end

  describe "розмір оголошує виклик" do
    it "renders the requested number of lines" do
      expect(bones(render_component(lines: 5))).to eq(5)
    end

    # ⊕ [DOC-T.131 · W1] Варіант `:balance` (форма `Wallets::BalanceDisplay`) знято разом із гаманцем.
  end

  describe "доступність" do
    it "announces loading via role=status" do
      html = render_component

      expect(html).to include('role="status"')
      expect(html).to include("Loading")
    end
  end
end
