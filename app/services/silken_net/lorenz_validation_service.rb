# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # [Lorenz de-risk / 05_05 §8] Ground-truth validation harness.
  #
  # Push-button correlation analysis of the DIRECT signals against field ground
  # truth, to be run once paired (telemetry, ground-truth) observations exist.
  #
  # PURE / READ-ONLY: every method is a pure function over the data passed in —
  # no DB reads/writes, no side-effects, no global state. Safe to run
  # anywhere (rake task, console, CI) without touching production records.
  #
  # Primary questions it answers (the live list is 05_05 §8.4 — read it there):
  #   • Does `stress_index` track ground-truth decline?        → spearman
  #   • Does device bio_status agree with expert labels?       → cohens_kappa
  #   • Is a stress detector safe (low false positives)?       → binary_metrics[:fpr]
  #
  # ⛔ "Does Z add predictive value over the direct signals" is NOT among them and
  # must not be re-added: Z = DCI-only was settled by the data-processing
  # inequality, not by a field season, and the acceptance criterion that would
  # have measured it was itself a false-positive trap — its baseline omitted
  # `temp`, which Z carries via ρ = 28 + 0.2·temp (05_05 §8.1).
  module LorenzValidationService
    module_function

    # Spearman rank correlation in [-1, 1]. Robust to non-linear monotonic
    # relationships — the right tool for "does higher stress_index mean sicker
    # tree" without assuming linearity. Ties resolved via average ranks.
    def spearman(xs, ys)
      refuse_unmeasured!(xs, ys)
      pearson(ranks(xs), ranks(ys))
    end

    # Pearson (linear) correlation in [-1, 1]. Сталий ряд — 0.0: звʼязку справді не видно, і
    # критерію ≥ 0.6 це не проходить; порожній — nil.
    def pearson(xs, ys)
      refuse_unmeasured!(xs, ys)
      n = xs.size
      return if n.zero?

      mean_x = xs.sum.to_f / n
      mean_y = ys.sum.to_f / n
      cov = var_x = var_y = 0.0
      xs.each_index do |i|
        dx = xs[i].to_f - mean_x
        dy = ys[i].to_f - mean_y
        cov += dx * dy
        var_x += dx * dx
        var_y += dy * dy
      end

      denom = Math.sqrt(var_x * var_y)
      denom.zero? ? 0.0 : (cov / denom).clamp(-1.0, 1.0)
    end

    # Cohen's κ — chance-corrected agreement between two categorical raters
    # (e.g. device-reported bio_status vs expert health label). 1.0 = perfect,
    # 0.0 = chance-level, <0 = worse than chance.
    # nil — збігтись чи розійтись не було на чому: ряд порожній чи сталий або спільної мітки немає. Формула дала б там
    # тотожний нуль (на спільній сталій — 1.0), а κ ≈ 0 є ОЧІКУВАНИМ значенням негативного контролю (05_05 §8.4).
    def cohens_kappa(rater_a, rater_b)
      refuse_unmeasured!(rater_a, rater_b)
      return if [ rater_a, rater_b ].any? { |rater| rater.uniq.size < 2 } || (rater_a & rater_b).empty?

      n = rater_a.size
      observed = rater_a.each_index.count { |i| rater_a[i] == rater_b[i] }.to_f / n
      expected = (rater_a | rater_b).sum do |label|
        (rater_a.count(label).to_f / n) * (rater_b.count(label).to_f / n)
      end

      ((observed - expected) / (1.0 - expected)).round(4)
    end

    # Confusion matrix + rates for a binary stress detector. FPR is the safety metric: the rate of
    # healthy trees wrongly flagged as stressed (→ a false verdict against the witness).
    # `predicted` і `actual` — лише true чи false: для Ruby істинні й «false», і нуль з чужого CSV.
    # Частка, де лічити нема чого, — nil: 0.0 без жодного здорового дерева читалось би «пройшов».
    def binary_metrics(predicted, actual)
      refuse_unmeasured!(predicted, actual, only: [ true, false ])
      pairs = predicted.zip(actual)
      tp = pairs.count([ true, true ])
      fp = pairs.count([ true, false ])
      fn = pairs.count([ false, true ])
      tn = pairs.count([ false, false ])

      {
        tp: tp, fp: fp, tn: tn, fn: fn,
        fpr: rate(fp, fp + tn),       # false-positive rate — verdict safety
        tpr: rate(tp, tp + fn),       # recall / sensitivity
        precision: rate(tp, tp + fp)
      }
    end

    # Top-level report over paired samples. Each sample is a Hash with at least
    # :stress_index and :ground_truth_decline (higher = sicker). If :z_value or
    # :sap_flow is present, it also gets its own MARGINAL Spearman ρ against
    # decline — the sap one feeds the VPD-confounder question (05_05 §8.4).
    # Ряд, який несе хоч один зразок, мусить нести кожен.
    # ⚠️ Marginal ρ is DESCRIPTIVE, never a verdict on Z: a non-zero
    # spearman_z_vs_decline is the expected signature of Z carrying weather, not
    # evidence that Z is predictive. No incremental figure is derived here.
    # ⛔ [E.64] Обовʼязкову пару перевіряємо ЯВНО, і це не педантизм: `nil.to_f`
    # дає `0.0`, тож зразки без ключа (інша назва колонки в чужому датасеті —
    # найімовірніший перший ужиток) віддавали б `spearman_stress_vs_decline: 0.0`
    # З ВИГЛЯДОМ ВИМІРУ. Тобто прилад, який має судити, чи працюють ПРЯМІ сигнали,
    # рапортував би «кореляції немає» саме тоді, коли не зміг її прочитати —
    # клас `ФОЛБЕК` (гілка є, виміру немає) на найдорожчому можливому місці.
    # 🔴 ПРОДОВИХ ВИКЛИКАЧІВ У СЕРВІСУ НУЛЬ: перший запуск буде людським, у полі, з CSV.
    MANDATORY_KEYS = %i[stress_index ground_truth_decline].freeze
    DESCRIPTIVE_RHOS = { z_value: :spearman_z_vs_decline, sap_flow: :spearman_sap_vs_decline }.freeze

    class MissingSampleKeyError < ArgumentError; end

    def report(samples)
      descriptive = DESCRIPTIVE_RHOS.select { |key, _| samples.any? { |s| !gap?(s[key]) } }

      samples.each_with_index do |s, i|
        # [E.64 (Б)] `nil` — теж «не виміряно» (стрес без прямого сигналу саме такий).
        missing = [ *MANDATORY_KEYS, *descriptive.keys ].select { |k| gap?(s[k]) }
        next if missing.empty?

        raise MissingSampleKeyError,
              "sample[#{i}] не має ключів #{missing.inspect} — вимір НЕ зроблено. " \
              "Присутні: #{s.keys.inspect}. ⛔ Не підставляй 0.0: порожнє означає " \
              "«не виміряно», ніколи «кореляції немає» (05_05 §8.4)."
      end

      decline = samples.pluck(:ground_truth_decline)
      out = { n: samples.size, spearman_stress_vs_decline: round(spearman(samples.pluck(:stress_index), decline)) }
      descriptive.each { |key, name| out[name] = round(spearman(samples.pluck(key), decline)) }
      out
    end

    # ── helpers ──────────────────────────────────────────────────────────
    # Пропуск — це `nil`, а з чужого CSV — і рядок: порожній чи «NA».
    def gap?(value) = value.to_s.match?(%r{\A\s*(n/?a)?\s*\z}i)

    # ⛔ Пропуск і пара різної довжини — не вимір, і це відмова, а не нуль: інакше «не
    # порахував» читалось би «пройшов».
    def refuse_unmeasured!(xs, ys, only: nil)
      gaps = [ xs, ys ].flat_map do |series|
        series.each_index.select { |i| only ? only.exclude?(series[i]) : gap?(series[i]) }
      end.uniq
      return if gaps.empty? && xs.size == ys.size

      raise ArgumentError, "ряди з #{xs.size} і #{ys.size} значень, на позиціях #{gaps} виміру немає — НЕ пораховано. " \
                           "⛔ Не підставляй 0 чи false: непарні зразки відкидають парами, а вирок детектора й мітка " \
                           "мусять бути true чи false (05_05 §8.4)."
    end

    # `Float()`, не `to_f`: інший текст замість числа мусить упасти, а не стати нулем.
    def ranks(arr)
      indexed = arr.map { |value| Float(value) }.each_with_index.sort_by(&:first)
      out = Array.new(arr.size)
      i = 0
      while i < indexed.size
        j = i
        # ТОЧНА рівність тут і є предметом: це виявлення ЗБІГІВ у рангуванні Спірмена.
        # Epsilon-порівняння злило б у звʼязку різні-але-близькі значення, тобто зіпсувало б сам ранг.
        j += 1 while j < indexed.size && indexed[j][0] == indexed[i][0]
        avg_rank = ((i + 1) + j) / 2.0 # 1-based ranks (i+1)..j averaged over ties
        (i...j).each { |k| out[indexed[k][1]] = avg_rank }
        i = j
      end
      out
    end

    def rate(numerator, denominator)
      (numerator.to_f / denominator).round(4) unless denominator.zero?
    end

    def round(value)
      value&.round(4)
    end
  end
end
