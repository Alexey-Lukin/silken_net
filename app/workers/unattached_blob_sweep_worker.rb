# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.28] Файли у сховищі, яких уже ніхто не тримає. Фото знімають із запису транзакцією, а байти —
# джобою після коміту: Redis мовчав чи процес помер між ними — і оригінал з EXIF (GPS техніка) лишався б
# назавжди, хоч журнал каже «знищено». Окремої мітки не треба: файл без вкладення і є невиконана робота.
#
# Мініатюру тримає варіант кадру, тож сюди вона не потрапляє. ⚠️ Стеля: вкладення запису, знесеного
# каскадом разом із деревом (`delete_all`), рядок має — такий файл для свіпу досі чийсь.
class UnattachedBlobSweepWorker
  include Sidekiq::Job
  sidekiq_options queue: "low", retry: 1

  # Щоб не сперечатись із джобою, яку щойно поставили. Дубль не шкодить: другій знищувати вже нічого.
  GRACE = 1.day

  def perform
    ActiveStorage::Blob.unattached.where(created_at: ..GRACE.ago).find_each(&:purge_later)
  end
end
