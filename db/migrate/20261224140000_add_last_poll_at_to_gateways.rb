# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.75 · ARCH.109] Час останнього poll-а Королеви з чинним HMAC — окремо від `last_seen_at`. MAC poll-а
# свіжості не несе (шапка `Downlink::PullMac`), тож живості він не доводить; він каже інше — чергу наказів є кому
# забрати (`Gateway#polling?`). NULL наявних рядків — «ще не поллила», і мітку поставить перший же poll.
#
# ⚠️ Порядок деплою: міграція РАНІШЕ за демон `coap`. Колонку пише він, у синхронному шляху відповіді: над старою
# схемою кожен poll падав би без відповіді, тобто без наказів і без часу.
class AddLastPollAtToGateways < ActiveRecord::Migration[8.1]
  def change
    add_column :gateways, :last_poll_at, :datetime
  end
end
