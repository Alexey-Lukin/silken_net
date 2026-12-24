# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [Lorenz de-risk / 05_05 §8] Unit coverage for the ground-truth validation harness.
# Pure functions — no DB. Verifies the stats are correct so the eventual
# ground-truth analysis can be trusted.
RSpec.describe SilkenNet::LorenzValidationService do
  describe ".pearson" do
    it "is +1.0 for a perfect positive linear relationship" do
      expect(described_class.pearson([ 1, 2, 3, 4 ], [ 2, 4, 6, 8 ])).to be_within(1e-9).of(1.0)
    end

    it "is -1.0 for a perfect negative linear relationship" do
      expect(described_class.pearson([ 1, 2, 3, 4 ], [ 8, 6, 4, 2 ])).to be_within(1e-9).of(-1.0)
    end

    # Стала — виміряна відсутність звʼязку, і критерію ≥ 0.6 вона не проходить; порожнеча — не вимір.
    it "is 0.0 for a constant series and nil for an empty one" do
      expect(described_class.pearson([ 5, 5, 5 ], [ 1, 2, 3 ])).to eq(0.0)
      expect(described_class.pearson([], [])).to be_nil
    end
  end

  describe ".spearman" do
    it "is +1.0 for a monotonic (non-linear) increasing relationship" do
      expect(described_class.spearman([ 1, 2, 3, 4 ], [ 1, 4, 9, 16 ])).to be_within(1e-9).of(1.0)
    end

    it "is -1.0 for monotonic decreasing" do
      expect(described_class.spearman([ 1, 2, 3, 4 ], [ 10, 7, 5, 1 ])).to be_within(1e-9).of(-1.0)
    end

    it "stays finite and bounded with tied ranks" do
      expect(described_class.spearman([ 1, 2, 2, 3 ], [ 1, 2, 3, 4 ])).to be_between(-1.0, 1.0)
    end
  end

  # ⛔ Прилад першою запустить людина в полі: пропуск, прочитаний здоровʼям, нулем чи «детектор не помилився», — це
  # «пройшов» там, де ніхто не міряв (05_05 §8.4).
  describe "a series that was not measured" do
    { pearson: [ 1, 2 ], spearman: [ 1, 2 ], cohens_kappa: %i[stress homeostasis],
      binary_metrics: [ true, false ] }.each do |statistic, (a, b)|
      # Порожня клітинка чужого CSV — рядок, а рядок для Ruby істинний: дерево без мітки лічилось би хворим.
      [ nil, "", "NA" ].each do |gap|
        it "is refused by .#{statistic}, naming the place of #{gap.inspect}" do
          expect { described_class.public_send(statistic, [ a, b, a ], [ a, gap, b ]) }.to raise_error(ArgumentError, /\[1\]/)
          expect { described_class.public_send(statistic, [ gap, b, a ], [ a, b, b ]) }.to raise_error(ArgumentError, /\[0\]/)
        end
      end

      it "is refused by .#{statistic} when the pair differs in length" do
        expect { described_class.public_send(statistic, [ a, b ], [ a, b, a ]) }.to raise_error(ArgumentError, /2 і 3/)
      end
    end

    # Для Ruby істинні й слово «false», і нуль: здорове дерево стало б хворим, а хибний крик на ньому — влучанням.
    it "is refused by .binary_metrics when a label is anything but true or false" do
      [ "false", 0 ].each do |label|
        expect { described_class.binary_metrics([ true, true ], [ true, label ]) }.to raise_error(ArgumentError, /\[1\]/)
      end
    end
  end

  describe ".cohens_kappa" do
    it "is 1.0 for identical raters across multiple labels" do
      a = %i[homeostasis stress anomaly homeostasis]
      expect(described_class.cohens_kappa(a, a.dup)).to eq(1.0)
    end

    it "is below 1.0 when raters disagree" do
      a = %i[homeostasis stress anomaly homeostasis]
      b = %i[homeostasis homeostasis anomaly stress]
      expect(described_class.cohens_kappa(a, b)).to be < 1.0
    end

    # κ ≈ 0 — ОЧІКУВАНЕ значення негативного контролю, а ненульове читається дефектом (05_05 §8.4): там, де збігтись чи
    # розійтись не було на чому, прилад не сміє сказати ні 0.0, ні 1.0.
    it "has no value where there was no chance to agree or disagree" do
      expect(described_class.cohens_kappa([], [])).to be_nil
      expect(described_class.cohens_kappa(%i[x x], %i[x x])).to be_nil
    end

    # Суцільно здорова ділянка: експерт про всі дерева каже одне, і κ тотожно нуль, скільки б прилад не кричав.
    it "has no value against a rater that never varies" do
      expect(described_class.cohens_kappa(%i[ok ok sick sick], %i[ok ok ok ok])).to be_nil
      expect(described_class.cohens_kappa(%i[ok ok ok ok], %i[ok sick sick ok])).to be_nil
    end

    # Прилад пише `:stress`, експерт у таблиці — «хвора»: збігу бути не могло, а нуль читався б «контроль пройдено».
    it "has no value when the raters share no label" do
      expect(described_class.cohens_kappa(%i[ok sick ok], %w[здорова хвора хвора])).to be_nil
    end
  end

  describe ".binary_metrics" do
    it "computes the confusion matrix + FPR/TPR/precision" do
      predicted = [ true, true, false, false, true ]
      actual    = [ true, false, false, true, false ]
      m = described_class.binary_metrics(predicted, actual)

      expect(m).to include(tp: 1, fp: 2, tn: 1, fn: 1)
      expect(m[:fpr]).to be_within(1e-4).of(2.0 / 3.0) # fp / (fp + tn) — slashing safety
      expect(m[:tpr]).to be_within(1e-4).of(0.5)        # tp / (tp + fn)
    end

    # Критерій — FPR < 5%: без жодного здорового дерева 0.0 читалось би «пройшов».
    it "has no rate where nothing could be counted" do
      expect(described_class.binary_metrics([ true, false ], [ false, false ])[:tpr]).to be_nil
      expect(described_class.binary_metrics([ true, false ], [ true, true ])[:fpr]).to be_nil
      expect(described_class.binary_metrics([ false, false ], [ true, false ])[:precision]).to be_nil
    end
  end

  describe ".report" do
    # ⛔ [E.64] Носій заборони «не підставляй 0.0 на відсутній вимір». Без цих
    # двох прикладів правка виглядає як коментар: `nil.to_f` мовчазний, а
    # продових викликачів у сервісу нуль, тож першим його запустить ЛЮДИНА в полі.
    context "when a sample lacks a mandatory key" do
      # [E.64 (Б)] Ключ є, а значення `nil` — стрес без прямого сигналу саме такий; `.to_f`
      # зробив би з нього виміряний нуль.
      it "ВІДМОВЛЯЄ і на nil-значенні ключа — «не виміряно», не нуль" do
        samples = [ { stress_index: nil, ground_truth_decline: 1.0 } ]

        expect { described_class.report(samples) }
          .to raise_error(described_class::MissingSampleKeyError, /stress_index/)
      end

      it "ВІДМОВЛЯЄ замість того, щоб віддати 0.0 з виглядом виміру" do
        samples = [
          { stress_index: 0.1, ground_truth_decline: 1.0 },
          { stress_index: 0.5 } # ground_truth_decline відсутній — інша назва колонки
        ]

        expect { described_class.report(samples) }
          .to raise_error(described_class::MissingSampleKeyError)
      end

      it "називає САМЕ той ключ і індекс — інакше в полі не знайти причини" do
        samples = [ { ground_truth_decline: 1.0 } ]

        expect { described_class.report(samples) }
          .to raise_error(described_class::MissingSampleKeyError, /sample\[0\].*stress_index/m)
      end
    end

    it "reports strong correlation when stress_index tracks ground-truth decline" do
      samples = (1..10).map { |i| { stress_index: i / 10.0, ground_truth_decline: i.to_f } }
      r = described_class.report(samples)

      expect(r[:n]).to eq(10)
      expect(r[:spearman_stress_vs_decline]).to be_within(1e-6).of(1.0)
    end

    it "reports each signal's own marginal rho against decline" do
      # sap_flow falls as decline rises (perfect inverse monotonic) → -1.0;
      # Z is constant noise → zero variance → 0.0. Both are DESCRIPTIVE: the
      # harness derives no incremental figure from the pair (05_05 §8.1).
      samples = [
        { stress_index: 0.1, ground_truth_decline: 1, z_value: 5, sap_flow: 9 },
        { stress_index: 0.5, ground_truth_decline: 5, z_value: 5, sap_flow: 5 },
        { stress_index: 0.9, ground_truth_decline: 9, z_value: 5, sap_flow: 1 }
      ]
      r = described_class.report(samples)

      expect(r[:spearman_sap_vs_decline]).to be_within(1e-6).of(-1.0)
      expect(r[:spearman_z_vs_decline]).to eq(0.0)
    end

    # Перший зразок ряд має, котрийсь далі — ні: `nil.to_f` намалював би кореляцію з пропуску.
    it "refuses a descriptive series with a gap in any sample, not only in the first" do
      samples = [
        { stress_index: 0.1, ground_truth_decline: 1, z_value: 5, sap_flow: 9 },
        { stress_index: 0.5, ground_truth_decline: 5, z_value: 5, sap_flow: nil }
      ]

      expect { described_class.report(samples) }
        .to raise_error(described_class::MissingSampleKeyError, /sample\[1\].*sap_flow/m)
    end

    it "names the sample and the key of a gap that came as text" do
      samples = [ { stress_index: "0.1", ground_truth_decline: "1" }, { stress_index: "NA", ground_truth_decline: "5" } ]

      expect { described_class.report(samples) }
        .to raise_error(described_class::MissingSampleKeyError, /sample\[1\].*stress_index/m)
    end

    # Колонка, порожня в усіх зразках, — ряд, якого не міряли, а не дірявий.
    it "omits the z_vs_sap block for samples that carry only stress_index" do
      samples = [ { stress_index: 0.1, ground_truth_decline: 1, sap_flow: "" } ]
      r = described_class.report(samples)

      expect(r).not_to have_key(:spearman_z_vs_decline)
      expect(r).not_to have_key(:spearman_sap_vs_decline)
    end

    it "claims no correlation over an empty set" do
      expect(described_class.report([])).to eq(n: 0, spearman_stress_vs_decline: nil)
    end
  end
end
