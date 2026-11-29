#!/usr/bin/env bash
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
psql=(psql -h localhost -U postgres -d recovery_fixture -v ON_ERROR_STOP=1 -qAt)
oid=00000000-0000-4000-8000-000000009000
c1=00000000-0000-4000-8000-000000009001
c2=00000000-0000-4000-8000-000000009002
m1=00000000-0000-4000-8000-000000009011
m2=00000000-0000-4000-8000-000000009012
"${psql[@]}" <<SQL
insert into public.taphoa_orders values('$oid','delivered','00000000-0000-4000-8000-000000000003','DG',9000,now());
insert into public.taphoa_command_log
select x.cmd::uuid,'save_order',jsonb_build_object('ok',true,'order',jsonb_build_object('id',o.id,'customer_id',o.customer_account_id,'status','done','displayCode','DG9000','items',jsonb_build_array(jsonb_build_object('qty',x.qty)))),now()-make_interval(mins=>3-x.qty)
from public.taphoa_orders o cross join (values('$c1',1),('$c2',2)) x(cmd,qty) where o.id='$oid';
insert into public.v21_messages
select x.mid::uuid,'00000000-0000-4000-8000-000000000001'::uuid,'00000000-0000-4000-8000-000000000004'::uuid,'','taphoa:'||l.command_id||':order-edit',l.created_at,null::timestamptz
from public.taphoa_command_log l join (values('$c1','$m1'),('$c2','$m2')) x(cmd,mid) on l.command_id=x.cmd::uuid;
SQL
claim(){
 "${psql[@]}" <<SQL
begin;
set local fixture.uid='00000000-0000-4000-8000-000000000002';
set local fixture.actor='00000000-0000-4000-8000-000000000001';
set local fixture.optin='yes';
select r->>'asset_id' from (select v21_private.taphoa_exact_notice_ticket('$oid','$1','customer') r) q;
select pg_sleep(0.5);
commit;
SQL
}
claim "$c1" >"$tmp/a" & a=$!
claim "$c1" >"$tmp/b" & b=$!
claim "$c2" >"$tmp/c" & c=$!
wait "$a";wait "$b";wait "$c"
asset1=$(grep -E '^[0-9a-f-]{36}$' "$tmp/a")
asset1b=$(grep -E '^[0-9a-f-]{36}$' "$tmp/b")
asset2=$(grep -E '^[0-9a-f-]{36}$' "$tmp/c")
test "$asset1" = "$asset1b"
test "$asset1" != "$asset2"
"${psql[@]}" <<SQL
insert into storage.objects(bucket_id,name,metadata,owner_id)
select 'v21-media',storage_key,jsonb_build_object('size',100,'mimetype','image/png'),'00000000-0000-4000-8000-000000000002'
from v21_private.taphoa_order_notice_image_uploads where message_id in ('$m1','$m2');
SQL
attach(){
 "${psql[@]}" <<SQL
begin;
set local fixture.uid='00000000-0000-4000-8000-000000000002';
set local fixture.actor='00000000-0000-4000-8000-000000000001';
set local fixture.optin='yes';
select v21_private.taphoa_exact_notice_attach('$oid',p.command_id,'customer',p.revision,p.asset_id,100,528,450)->>'message_id'
from v21_private.taphoa_exact_notice_proofs p where p.command_id='$1';
select pg_sleep(0.5);
commit;
SQL
}
attach "$c2" >"$tmp/d" & d=$!
attach "$c1" >"$tmp/e" & e=$!
attach "$c1" >"$tmp/f" & f=$!
wait "$d";wait "$e";wait "$f"
grep -qx "$m2" "$tmp/d";grep -qx "$m1" "$tmp/e";grep -qx "$m1" "$tmp/f"
test "$("${psql[@]}" -c "select count(*) from public.v21_media_assets where message_id in ('$m1','$m2')")" = 2
test "$("${psql[@]}" -c "select count(*) from public.v21_messages where id in ('$m1','$m2')")" = 2
test "$("${psql[@]}" -c "select count(*) from public.taphoa_command_log where command_id in ('$c1','$c2')")" = 2
echo 'E6b concurrent exact tickets and ACK: two revisions, two assets, repeat same asset, two original messages.'
