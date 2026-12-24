# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 🍪 SESSION COOKIE CONFIGURATION (SESS audit category)
# = ===================================================================
# The dashboard uses cookie-based sessions for the browser flow (see
# Api::V1::BaseController#authenticate_user! → Session.from_cookie). API
# clients (mobile / Gateway) use Bearer tokens and are unaffected.
#
# Hardening:
#   • httponly:    true      — block JavaScript access (XSS theft).
#   • secure:      true (prod)— never sent over plain HTTP.
#   • same_site:   :lax      — block cross-site POST CSRF while still
#                              allowing top-level navigation from an emailed
#                              link (password-reset lands mid-session).
#   • expire_after: 14.days  — bound the lifetime of a stolen cookie. The store
#                              below extends it for whoever keeps coming.
#   • key:         prefixed  — namespaced so multiple tenants on one host
#                              cannot collide.

# [SEC.16] Cookie їде лише з відповіддю, що ЗМІНИЛА сесію. Штатне сховище з `expire_after` пише його кожною відповіддю,
# станом на мить запиту, — тож сторінка, що стартувала раніше, а дійшла пізніше (Turbo підвантажує її вже при наведенні),
# вертала попередню організацію після перемикання і вхід після виходу. Стеля: відповідь, що сесію змінила (POST із
# повідомленням), несе її цілком, тож запізніла вертає організацію й далі — `04_03 §1.2`.
# 🔴 Порівняння мусить стояти тут, а не в `after_action`: CSRF-токен і flash лягають у сесію вже після екшена, і без них
# свіжа сторінка входу лишилась би без cookie, тобто не приймала б власної форми.
class ChangedSessionCookieStore < ActionDispatch::Session::CookieStore
  # Хто лише читає, сесії не міняє, тож строк йому подовжує мітка.
  RENEW_AFTER = 1.day

  private

  def commit_session?(req, session, options)
    super && (session.to_hash != (get_cookie(req) || {}) || session["renewed_at"].to_i < RENEW_AFTER.ago.to_i)
  end

  def write_session(req, sid, session_data, options)
    super(req, sid, session_data.merge("renewed_at" => Time.current.to_i), options)
  end
end

Rails.application.config.session_store ChangedSessionCookieStore,
  key:          "_silken_net_session",
  httponly:     true,
  secure:       Rails.env.production?,
  same_site:    :lax,
  expire_after: 14.days
