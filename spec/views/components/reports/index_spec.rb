# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Reports::Index do
  # [TEST.12] Реальна незбережена `Organization` — компонент читає з неї рівно
  # `name`, але підробка тут була безпідставною: модель віддає це поле сама.
  def build_org(id: 1, name: "ForestDAO")
    Organization.new(id: id, name: name)
  end

  # 🔴 **Фікстура ліпилась із того, що компонент ЧИТАЄ, а не з того, що
  # контролер ПЕРЕДАЄ — і пропущений ключ ховав не хибне значення, а ЦІЛУ
  # ГІЛКУ.** Контролер клав більше ключів, ніж оголошував мок:
  # бракувало `clusters_measured`/`clusters_total`, тож
  # `measurement_coverage(nil, nil)` віддавав `nil`, і підпис покриття
  # [ARCH.84] не рендерився в ЖОДНОМУ прикладі файлу. Так само недосяжною була
  # гілка `health_score: nil` («не виміряно»).
  #
  # Детектор механічний і дешевий: **звір МНОЖИНУ ключів фікстури з тією, що
  # будує контролер** — правило «бери значення з рядка контролера» стосувалось
  # ЗНАЧЕНЬ і про повноту набору мовчало.
  # Середнє — з хвостом, як його віддає `AVG`: на рівному 0.88 сирий дріб від округленого не відрізнити.
  def build_summary(monitored_trees: 300, health_score: 0.8733333333333334,
                    total_clusters: 7, under_threat: false, clusters_heard: 7,
                    clusters_measured: 5, clusters_total: 7)
    {
      monitored_trees: monitored_trees,
      total_clusters: total_clusters,
      health_score: health_score,
      clusters_measured: clusters_measured,
      clusters_total: clusters_total,
      under_threat: under_threat,
      clusters_heard: clusters_heard
    }
  end

  let(:org)     { build_org }
  let(:summary) { build_summary }
  let(:html)    { render_component(organization: org, summary: summary) }

  describe "header section" do
    it "renders the Archive Reports Hub heading" do
      expect(html).to include("The Archive")
    end

    it "renders organization name" do
      expect(html).to include("ForestDAO")
    end
  end

  describe "performance stats" do
    it "renders Monitored Trees stat card" do
      expect(html).to include("Monitored Trees")
    end

    it "renders Health Score stat card" do
      expect(html).to include("Health Score")
    end

    # ⊕ [DOC-T.131 · W1] Картку балів гаманців (ARCH.88) знято разом із гаманцем.
    it "renders no growth-points card, never «SCC Minted» (W1)" do
      expect(html).not_to include("Growth Points Accrued")
      expect(html).not_to include("SCC Minted")
    end

    # ⊕ [ARCH.123] Картку договірної суми знято разом із договором NaaS.
    it "renders no Contracted Amount stat card (ARCH.123)" do
      expect(html).not_to include("Contracted Amount")
    end

    it "renders Sectors stat card" do
      expect(html).to include("Sectors")
    end

    # «Чисто» було б вироком: відсутність критичної тривоги каже лише те, що каже, і лише про сектори, які чути.
    it "claims no critical threats only on the strength of the sectors that are heard" do
      expect(html).to include("Threat Level: NO CRITICAL THREATS\"")
      expect(render_component(organization: org, summary: build_summary(clusters_heard: 3)))
        .to include("Threat Level: NO CRITICAL THREATS heard 3 of 7")
      expect(render_component(organization: org, summary: build_summary(clusters_heard: 0))).to include("Threat Level: NO SIGNAL\"")
    end

    it "renders Threat Level as ACTIVE when under_threat is true" do
      html = render_component(organization: org, summary: build_summary(under_threat: true))
      expect(html).to include("ACTIVE")
    end

    # 🔴 У всьому файлі доти не було ЖОДНОГО піна на значення — перевірялись самі
    # мітки, ще й через `aria-label`, тобто зелені навіть при знищеному
    # текстовому вузлі. Тож підміна будь-якого ключа `summary` на сусідній
    # проходила непоміченою.
    it "renders the values, not just their labels" do
      expect(html).to include("300")
    end

    it "prints the average health as a percentage, not as a raw fraction" do
      expect(html).to include("Health Score: 87.3%")
      expect(html).not_to include("0.87333")
    end
  end

  # 🔴 Обидві гілки доти були НЕДОСЯЖНІ: фікстура не подавала
  # `clusters_measured`/`clusters_total`, тож `measurement_coverage` завжди
  # віддавав `nil` і підпис покриття не рендерився ніколи. [ARCH.84]
  describe "measurement honesty [ARCH.84]" do
    # ⚠️ Пін цілить у САМ підпис покриття, а не в числа: «5» і «7» присутні в
    # документі й з інших карток. Перша редакція цього прикладу ще й несла
    # негативну половину `not_to include("Health Score: ")` — і вона не могла
    # пройти НІКОЛИ, бо `StatCard` кладе в `aria-label` рядок «Health Score:
    # 0.88 …», тобто цей підрядок є при будь-якій поведінці. Спіймано падінням.
    it "shows the coverage when only part of the clusters is measured" do
      expect(html).to include("5 of 7 measured")
    end

    # Повне покриття СВІДОМО не друкує підпис (`measured == total` → nil):
    # «виміряно все» не потребує застереження.
    it "stays silent about coverage when every cluster is measured" do
      html = render_component(organization: org, summary: build_summary(clusters_measured: 7, clusters_total: 7))

      expect(html).to include("Health Score")
    end

    # Друга недосяжна гілка: без виміру картка мусить сказати це СЛОВАМИ, а не
    # порожнім вузлом — інакше `aria-label` стає «Health Score: » і замовкає.
    it "says «not measured» instead of rendering an empty value" do
      html = render_component(organization: org, summary: build_summary(health_score: nil))

      expect(html).to include(I18n.t("ui.measurement.not_measured"))
    end
  end

  describe "report cards" do
    # ⊕ [DOC-T.131 · W1] Звіт `carbon_absorption` (бали гаманців під заголовком про вуглець) знято.
    it "renders no Carbon Absorption Report card (W1)" do
      expect(html).not_to include("Carbon Absorption Report")
    end

    # ⊕ [ARCH.123] Звіт `financial_summary` (і з ним список доступних звітів та експорт CSV/PDF)
    # знято разом із договором NaaS: він складався лише з договірних рядків.
    it "renders no report cards and no export links (ARCH.123)" do
      expect(html).not_to include("Financial Summary Report")
      expect(html).not_to include("Available Reports")
      expect(html).not_to include("financial_summary")
      expect(html).not_to include(".csv")
      expect(html).not_to include(".pdf")
    end
  end
end
