-- Ganti Jam: pemakaian saldo (debit) boleh di hari dan jam berapa pun.
-- Sebelumnya hanya satu hari Senin-Jumat pukul 08.00-17.00 WIB.
-- Tidak berubah: maksimal 24 jam per pengajuan, saldo harus cukup, tidak boleh
-- bertumpuk dengan pengajuan lain, approval manager, dan hitungan jam tambahan (credit).
create or replace function private.workos_time_minutes(p_kind text, p_start timestamp with time zone, p_end timestamp with time zone, p_break integer)
 returns integer
 language plpgsql
 immutable
 set search_path to ''
as $function$
declare s timestamp; e timestamp; d date; regular_seconds numeric:=0; total_minutes integer; eligible integer;
begin
 if p_kind is null or p_kind not in ('credit','debit') or p_start is null or p_end is null or not isfinite(p_start) or not isfinite(p_end) or p_end<=p_start or p_end-p_start>interval '24 hours' or p_break is null or p_break<0 then raise exception 'Rentang waktu tidak valid. Maksimal 24 jam per pengajuan.'; end if;
 if date_trunc('minute',p_start)<>p_start or date_trunc('minute',p_end)<>p_end then raise exception 'Gunakan waktu dengan ketelitian menit.'; end if;
 total_minutes:=extract(epoch from (p_end-p_start))::integer/60;
 if p_kind='debit' then
  if p_break<>0 then raise exception 'Pemakaian saldo tidak memakai potongan istirahat.'; end if;
  return total_minutes;
 end if;
 s:=p_start at time zone 'Asia/Jakarta'; e:=p_end at time zone 'Asia/Jakarta'; d:=s::date;
 while d<=e::date loop
  if extract(isodow from d) between 1 and 5 then
   regular_seconds:=regular_seconds+greatest(0,extract(epoch from least(e,d+time '17:00')-greatest(s,d+time '08:00')));
  end if;
  d:=d+1;
 end loop;
 eligible:=total_minutes-regular_seconds::integer/60;
 if p_break>=eligible then raise exception 'Tidak ada durasi yang dapat dihitung setelah dikurangi istirahat.'; end if;
 return eligible-p_break;
end $function$;
