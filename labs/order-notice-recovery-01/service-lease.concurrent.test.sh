#!/usr/bin/env bash
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
psql=(psql -h localhost -U postgres -d recovery_fixture -v ON_ERROR_STOP=1 -qAt)
claim() {
 "${psql[@]}" <<'SQL'
begin;
set local role service_role;
set local fixture.optin='yes';
select coalesce(r->>'mode',r->>'reason') from (select public.taphoa_notice_service_claim('00000000-0000-4000-8000-000000000038') r) q;
select pg_sleep(0.4);
commit;
SQL
}
claim >"$tmp/a" & a=$!
claim >"$tmp/b" & b=$!
wait "$a"; wait "$b"
test "$(cat "$tmp/a" "$tmp/b" | grep -c '^render_original$')" = 1
test "$(cat "$tmp/a" "$tmp/b" | grep -c '^active_or_complete$')" = 1
test "$("${psql[@]}" -c "select attempts from v21_private.taphoa_notice_service_jobs where message_id='00000000-0000-4000-8000-000000000038'")" = 1
test "$("${psql[@]}" -c "select count(*) from v21_private.taphoa_order_notice_image_uploads where message_id='00000000-0000-4000-8000-000000000038'")" = 1
echo 'E3b concurrent service claim: one lease, one ticket, one original staff message.'
