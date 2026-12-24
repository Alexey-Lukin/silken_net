# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class TreeFamiliesController < BaseController
      before_action :authorize_admin!
      # [SEC]: TreeFamily = ГЛОБАЛЬНА довідкова таблиця (не org-scoped), і її
      # поля мутує super_admin, бо радіус вибуху глобальний (найгостріше з них —
      # коефіцієнт секвестрації, що вів у мінт, — знято зрізом W1). ⛔ [FW.66] Пару `critical_z_min/max` знято — порогом, яким
      # пристрій рахує статус, вона так і не стала (видачу FW.8 знято разом із нею),
      # а сервер судить DCI заводською смугою (`Tree::DEVICE_DEFAULT_LORENZ_BAND`).
      # (on-chain параметри вже Timelock-governed, off-chain константи
      # заслуговують на еквівалентний захист.)
      before_action :authorize_super_admin!, only: [ :new, :create, :edit, :update ]
      before_action :set_family, only: [ :show, :edit, :update ]

      # --- РЕЄСТР ГЕНОМІВ ---
      def index
        @pagy, @families = pagy(TreeFamily.alphabetical)
        populations = populations_of(@families)

        respond_to do |format|
          format.json do
            render json: {
              data: TreeFamilyBlueprint.render_as_hash(@families, view: :index, populations: populations),
              pagy: pagy_metadata(@pagy)
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("tree_families.index_title"),
              component: TreeFamilies::Index.new(families: @families, populations: populations, pagy: @pagy, current_user: current_user)
            )
          end
        end
      end

      # --- ДЕТАЛІ ПОРОДИ ---
      def show
        respond_to do |format|
          format.json { render json: TreeFamilyBlueprint.render_as_hash(@family, view: :show) }
          format.html do
            render_dashboard(
              title: I18n.t("tree_families.show_title", name: @family.name),
              component: TreeFamilies::Show.new(family: @family)
            )
          end
        end
      end

      def new
        @family = TreeFamily.new
        render_dashboard(
          title: I18n.t("tree_families.new_title"),
          component: TreeFamilies::Form.new(family: @family)
        )
      end

      def create
        @family = TreeFamily.new(family_params)
        if save_with_trail(@family, action: "tree_family_created", organization: nil)
          respond_to do |format|
            format.json { render json: { data: TreeFamilyBlueprint.render_as_hash(@family, view: :show) }, status: :created }
            format.html { redirect_to tree_families_path, success: I18n.t("flash.tree_families.created") }
          end
        else
          respond_to do |format|
            format.json { render_validation_error(@family) }
            # [SEC.25] `status:` тут несучий, а не косметика: Turbo Drive вимагає, щоб
            # відповідь на сабміт була або редиректом, або 4xx/5xx — на `200` без
            # редиректу воно кидає «Form responses must redirect to another location»
            # у консоль і НЕ оновлює сторінку взагалі. Тобто без цього рядка форма з
            # помилкою виглядає для оператора як мертва кнопка. Дзеркалить JSON-гілку
            # рядком вище, яка 422 віддавала завжди.
            format.html do
              render_dashboard(title: I18n.t("tree_families.create_error_title"),
                               component: TreeFamilies::Form.new(family: @family),
                               status: :unprocessable_content)
            end
          end
        end
      end

      def edit
        render_dashboard(
          title: I18n.t("tree_families.edit_title", name: @family.name),
          component: TreeFamilies::Form.new(family: @family)
        )
      end

      def update
        @family.assign_attributes(family_params)
        if save_with_trail(@family, action: "tree_family_changed", organization: nil)
          respond_to do |format|
            format.json { render json: { data: TreeFamilyBlueprint.render_as_hash(@family, view: :show) } }
            format.html { redirect_to tree_family_path(@family), success: I18n.t("flash.tree_families.updated") }
          end
        else
          respond_to do |format|
            format.json { render_validation_error(@family) }
            format.html do
              render_dashboard(title: I18n.t("tree_families.update_error_title"),
                               component: TreeFamilies::Form.new(family: @family),
                               status: :unprocessable_content)
            end
          end
        end
      end

      private

      # Довідник спільний, ліс — ні: лічильник по всій платформі показував би адмінові чужий парк. Не-bang, бо
      # сторінка безтенантна (ARCH.83): поза контекстом усю платформу бачить лише super_admin.
      def populations_of(families)
        trees = acting_organization&.trees || (current_user.super_admin? ? Tree.all : Tree.none)
        trees.active.where(tree_family: families).group(:tree_family_id).count
      end

      def set_family
        @family = TreeFamily.find(params[:id])
      end

      def family_params
        params.require(:tree_family).permit(
          :name, :scientific_name,
          :bark_thickness, :foliage_density, :fire_resistance_rating
        )
      end
    end
  end
end
