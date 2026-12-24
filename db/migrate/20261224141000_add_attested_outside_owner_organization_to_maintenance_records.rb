# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [E.20] «Підписав хтось поза організацією власника дерева» — факт МИТІ підпису, тож він
# записується разом із ним (`MaintenanceRecord#attest!`), а не виводиться на показі: стирання
# акаунта забирає в людини організацію, і вивід заднім числом робив підпис колеги «чужим».
#
# Наявні засвідчені рядки дістають `false`, тобто «не оголошено»: бази з даними немає —
# production не деплоївся, canopy на підйомі перезасівають (`structure.sql`), сіди підписів не ставлять.
class AddAttestedOutsideOwnerOrganizationToMaintenanceRecords < ActiveRecord::Migration[8.1]
  def change
    add_column :maintenance_records, :attested_outside_owner_organization, :boolean, null: false, default: false
  end
end
