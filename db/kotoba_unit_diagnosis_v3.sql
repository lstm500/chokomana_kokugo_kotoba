-- 国語（ことば）単元別つまずき判定 v3（2026-12-25、keewulninyoeylgflshb に適用済み。再現用の控え）
-- レポートPDF: chokomana_kanri/tools/kotoba_weekly_report.py
--
-- 関数の整理（どれが現役か）
--   v3（このファイル）              ：現役。週次レポート（木曜の定期実行）が呼ぶ。
--   v2（kotoba_unit_diagnosis_v2.sql）：予備。v3 が失敗したときだけ定期実行が呼ぶ。v3 が安定したら削除の候補。
--   v1（kotoba_unit_diagnosis.sql）  ：旧。どこからも呼ばれていない。削除の候補。
--   これらの関数を呼ぶのは週次レポートだけ（国語アプリ・みまもりからは呼ばれていない。2026-12-25 に確認）。
--
-- v2 から変えたこと（rule: kotoba-unit-diag-v3）。判定の考え方は v2 と同じ（v2 のファイルの説明を参照）。
--  1. 場面・穴埋めの誤答で、その言葉の意味の問題も正解できていないものは meaning_missing（前提知識不足）とし、
--     意味の問題そのものの誤答（not_known・new_word＝単純な知識不足）と分ける。v2 ではどちらも not_known だった。
--  2. 級（level）を返す。レポートに skills（単元・問題の形・級ごとの全期間の記録）を足し、前提を遡って状態を確かめられるようにした。
--  3. （2026-12-26）effort・effort_cells：今週と前週の取り組みを比べる材料（学習日数・級ごとの解答数・初めての言葉・
--     前回まちがえた言葉の解き直し・前回正解した言葉の維持・読み上げの有無）。
--     effort_speed：正解までの時間の中央値（単元・級ごと）。
--  5. （2026-12-27）examples を段階ごとに3語から5語に（親と学習しようリストの候補に使う）。
--  4. （2026-12-27）unit_labels：単元の名前（アプリの画面と同じ。教材の台帳の label）。
--  v2 を作り直さず別名にしたのは、返す列を足すには関数の削除が要るため（削除せずに足せる形にした）。

create or replace function public.cm_kotoba_unit_facts_v3(p_profile text, p_from timestamptz, p_to timestamptz)
returns table(occurred_at timestamptz, unit text, sub text, word text, question_id text, is_correct boolean, read_aloud boolean,
  absent boolean, factor text, evidence text, chosen_text text, correct_text text, reason text, level text)
language sql stable set search_path = '' as $function$
with base as (
 select e.occurred_at, e.attempt_id, e.question_id, e.payload p
 from public.chokomana_learning_events e
 where e.profile_id=p_profile and e.source_app='kotoba' and e.event_type='response_submitted'
   and (e.payload->>'response_index')::int=1 and coalesce(e.payload->>'assessment_method','automatic')='automatic'
   and e.occurred_at<p_to),
cat as (select distinct on (c.entry_id) c.entry_id, c.payload qp from public.chokomana_learning_catalog c
  where c.source_app='kotoba' and c.entry_type='question' and c.entry_id in (select question_id from base)
  order by c.entry_id, c.published_at desc),
act as (select a.payload->'result'->>'response_id' rid, max(a.payload->'result'->>'reason') reason
  from public.chokomana_learning_events a
  where a.profile_id=p_profile and a.source_app='kotoba' and a.event_type='learning_activity'
    and a.payload->>'activity_type'='reason_selected' and a.occurred_at<p_to+interval '1 hour' group by 1),
r as (
 select b.occurred_at, b.question_id, c.qp,
  split_part(c.qp->'skill_ids'->>0,'.',2) unit,
  coalesce(nullif(split_part(c.qp->'skill_ids'->>1,'.',3),''),'main') sub,
  c.qp->'content_snapshot'->>'word' word,
  c.qp->>'difficulty_id' level,
  -- 以前の記録と照らすときの単位。分類は言葉の組ではなく「仲間の名前」（答え）でそろえる。
  case when split_part(c.qp->'skill_ids'->>0,'.',2)='group' then c.qp->'content_snapshot'->>'answer' else c.qp->'content_snapshot'->>'word' end hkey,
  coalesce((b.p->>'is_correct')::boolean,false) ok,
  coalesce(b.p->>'response_status'='dont_know',false) dk,
  (b.p->>'question_read_aloud')::boolean ra,
  coalesce(b.p->>'choice_variant'='none_correct_v1',false) absent,
  b.p->'response_value'->>'choice_id' chosen_id,
  b.p->>'extra_choice_text' extra_text,  -- 借りた選択肢の文字（2026-12-25 以降のアプリが記録）
  coalesce(b.p->>'correct_choice_id', c.qp->'correct_answer_spec'->>'choice_id') cid,
  a.reason
 from base b join cat c on c.entry_id=b.question_id left join act a on a.rid=b.p->>'response_id'),
w as (select r.*, t.tag,
   coalesce(r.chosen_id='choice-none-of-these-v1',false) chose_none,
   case when r.chosen_id='choice-none-of-these-v1' then 'どれでもない'
        when r.chosen_id='choice-extra-distractor-v1' then coalesce(t.choice_text, regexp_replace(r.extra_text,'\[\[([^|\]]+)\|[^\]]+\]\]','\1','g'), '（入れかえの選択肢）')
        else coalesce(t.choice_text, (select regexp_replace(o,'\[\[([^|\]]+)\|[^\]]+\]\]','\1','g')
          from jsonb_array_elements_text(r.qp->'content_snapshot'->'options') o
          where 'choice-'||left(encode(sha256(convert_to(o,'UTF8')),'hex'),16)=r.chosen_id limit 1)) end chosen,
   -- 正解を抜いた形（どれでもないが正解）では、教えるときに要る本当の答えも添える
   case when r.cid='choice-none-of-these-v1' then 'どれでもない（答え：'||regexp_replace(r.qp->'content_snapshot'->>'answer','\[\[([^|\]]+)\|[^\]]+\]\]','\1','g')||'）'
        else coalesce(ct.choice_text, regexp_replace(r.qp->'content_snapshot'->>'answer','\[\[([^|\]]+)\|[^\]]+\]\]','\1','g')) end correct_t,
   (select count(*) from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.occurred_at<r.occurred_at) seen_n,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.ok and r2.occurred_at<r.occurred_at) ok_before,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.sub=r.sub and r2.ok and r2.occurred_at<r.occurred_at) ok_before_same,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.sub=r.sub and r2.ok and not r2.absent and r2.occurred_at<r.occurred_at) shown_ok_before,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.sub='meaning' and r2.ok and r2.occurred_at<r.occurred_at) meaning_ok_before,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.sub='meaning' and r2.occurred_at<r.occurred_at) meaning_seen_before,
   coalesce((select r2.ok from r r2 where r2.unit=r.unit and r2.hkey=r.hkey and r2.sub=r.sub and r2.absent=r.absent and r2.ra
     and r2.occurred_at<r.occurred_at order by r2.occurred_at desc limit 1),false) last_voice_ok
 from r
 left join public.chokomana_kotoba_choice_tags t on t.question_id=r.question_id and t.choice_id=r.chosen_id
 left join public.chokomana_kotoba_choice_tags ct on ct.question_id=r.question_id and ct.choice_id=r.cid
 where r.occurred_at>=p_from),
f as (select w.*,
 case when w.ok then null
  when w.ra is false and w.last_voice_ok and w.unit not in ('logic','reading','group') then 'text_barrier'
  when w.unit='reading' then 'reading_'||w.sub
  when w.unit='logic' then 'logic_'||case
    when w.sub in ('logic_21','logic_17','logic_30','logic_09','logic_12','logic_19') then 'refer'
    when w.sub in ('logic_36','logic_26','logic_22','logic_15','logic_14','logic_04') then 'order'
    when w.sub in ('logic_27','logic_07','logic_25','logic_24','logic_33','logic_03','logic_18','logic_31','logic_32') then 'rule'
    when w.sub in ('logic_01','logic_08','logic_34','logic_35') then 'all_some'
    when w.sub in ('logic_02','logic_10','logic_20','logic_11','logic_29') then 'narrow'
    else 'cause' end
  when w.unit='usage' then case when w.tag='meaning_link' then 'reverse' else 'context' end
  when w.unit in ('opposite','synonym') and not w.dk and not w.chose_none and w.tag='meaning_link' then 'axis_swap'
  when w.unit in ('opposite','synonym') and not w.dk and not w.chose_none and (w.tag='shape_similar' or w.reason='similar') then 'shape'
  when w.unit='group' and w.hkey ~ '(動詞|形容詞|名詞|副詞|接続詞)' then 'grammar_term'
  when w.absent and not w.dk and w.shown_ok_before then 'cant_reject'
  when w.unit in ('idiom','proverb','fourchar') and w.sub in ('scene','cloze') then
   case when w.meaning_ok_before and not w.dk then case w.sub when 'scene' then 'scene_link' else 'form_vague' end
        when w.ok_before_same and not w.dk then 'fading'
        when w.meaning_seen_before then 'meaning_missing'
        when w.seen_n=0 then 'new_word'
        else 'pending' end
  when w.unit in ('idiom','proverb','fourchar') then
   case when w.ok_before_same and not w.dk then 'fading' when w.seen_n>0 then 'not_known' else 'new_word' end
  else case when w.ok_before and not w.dk then 'fading' when w.seen_n>0 then 'not_known' else 'new_word' end
 end factor
 from w)
select f.occurred_at, f.unit, f.sub, f.word, f.question_id, f.ok, f.ra, f.absent, f.factor,
 case when f.ok then null else concat_ws('／',
  case f.factor
   when 'text_barrier' then '同じ問題を読み上げありでは正解'
   when 'axis_swap' then '「'||coalesce(f.chosen,'')||'」を選んだ'
   when 'shape' then case when f.tag='shape_similar' then '「'||coalesce(f.chosen,'')||'」を選んだ' else null end
   when 'cant_reject' then '正解が出る形では正解'
   when 'scene_link' then '意味○→場面×'
   when 'form_vague' then '意味○→穴埋め×'
   when 'fading' then '前は正解'
   when 'new_word' then '初めて出た言葉'
   when 'pending' then '意味の問題は未出題'
   when 'grammar_term' then '品詞の名前を答える問題'
   when 'meaning_missing' then '意味の問題も×'
   when 'not_known' then case when not f.ok_before then (f.seen_n+1)||'回出て正解なし'
                              when f.dk then null else '意味の問題で正解なし' end
   when 'context' then '前後とつながらない言葉'
   else null end,
  case when f.dk then '「わからない」を選んだ'
       when f.chose_none and not f.absent then '正解があるのに「どれでもない」' end,
  case f.reason when 'thought_right' then '本人：答えだと思った' when 'unsure' then '本人：迷って選んだ'
       when 'similar' then '本人：言葉が似ていた' when 'no_answer' then '本人：答えがないと思った'
       when 'question_unclear' then '本人：問題がよく分からなかった' end) end,
 f.chosen, f.correct_t, f.reason, f.level
from f order by f.occurred_at $function$;

revoke all on function public.cm_kotoba_unit_facts_v3(text,timestamptz,timestamptz) from public,anon,authenticated;
grant execute on function public.cm_kotoba_unit_facts_v3(text,timestamptz,timestamptz) to service_role;


-- 週次レポート（直近4週で判定、今週と前週の数字つき）。v2 と同じ形に skills を足した。
--  read_aloud_paired：同じ問題（同じ形）を「読み上げあり」「文字だけ」の両方で解いたものだけで比べた正答率（全期間）。
--    v1 の read_aloud は、読み上げありと文字だけで解いた問題そのものが違うため、難しさの差が混ざっていた。
create or replace function public.cm_kotoba_weekly_report_v3(p_profile text, p_now timestamptz default now())
returns jsonb language sql stable set search_path = '' as $function$
with fa as (select * from public.cm_kotoba_unit_facts_v3(p_profile, '2000-01-01'::timestamptz, p_now)),
f as (select * from fa where occurred_at>=p_now-interval '28 days'),
wk as (select case when occurred_at>=p_now-interval '7 days' then 'this' when occurred_at>=p_now-interval '14 days' then 'prev' end k, * from f),
summ as (select k, count(*) n, count(*) filter (where is_correct) ok, count(distinct unit) units from wk where k is not null group by k),
ra as (select read_aloud v, count(*) n, count(*) filter (where is_correct) ok from f where read_aloud is not null group by 1),
pq as (select avg(is_correct::int) filter (where read_aloud) v, avg(is_correct::int) filter (where not read_aloud) t
       from fa where read_aloud is not null and word is not null group by unit, word, sub, absent
       having count(*) filter (where read_aloud)>0 and count(*) filter (where not read_aloud)>0),
-- 単元・問題の形・級ごとの記録（全期間。前提を遡って状態を確かめるために使う）
sk as (select unit, sub, level, count(*) n_all, count(*) filter (where is_correct) ok_all,
        count(*) filter (where rn<=5) r5_n, count(*) filter (where rn<=5 and is_correct) r5_ok,
        to_char(max(occurred_at) at time zone 'Asia/Tokyo','YYYY-MM-DD') last_at,
        count(*) filter (where occurred_at>=p_now-interval '28 days') n4w,
        count(*) filter (where occurred_at>=p_now-interval '28 days' and not is_correct) ng4w
       from (select fa.*, row_number() over (partition by unit, sub, level order by occurred_at desc) rn from fa) x group by 1,2,3),
-- 今週の取り組みの評価の材料（2026-12-26）。同じ言葉の「前回の答え」と比べる（k=1 は初めて出た言葉）。
h as (select fa.*, row_number() over w k, lag(is_correct) over w prev_ok from fa window w as (partition by unit, word order by occurred_at)),
hw as (select case when occurred_at>=p_now-interval '7 days' then 'this' when occurred_at>=p_now-interval '14 days' then 'prev' end wk, * from h
       where occurred_at>=p_now-interval '14 days'),
eff as (select wk, count(distinct (occurred_at at time zone 'Asia/Tokyo')::date) days, count(*) n, count(*) filter (where is_correct) ok,
        count(distinct unit) units,
        count(*) filter (where word is not null and k=1) new_n, count(*) filter (where word is not null and k=1 and is_correct) new_ok,
        count(*) filter (where prev_ok is false) retry_n, count(*) filter (where prev_ok is false and is_correct) retry_ok,
        count(*) filter (where prev_ok) keep_n, count(*) filter (where prev_ok and is_correct) keep_ok,
        count(*) filter (where read_aloud is false) text_n, count(*) filter (where read_aloud is false and is_correct) text_ok,
        count(*) filter (where read_aloud) voice_n, count(*) filter (where read_aloud and is_correct) voice_ok
        from hw group by wk),
cells as (select wk, unit, level, count(*) n, count(*) filter (where is_correct) ok from hw group by 1,2,3),
-- 速さ：正解した最初の答えの、答えるまでの時間の中央値（単元・級ごと、今週と前週）。そろばんのレポートと同じ見方。
lat as (select case when e.occurred_at>=p_now-interval '7 days' then 'this' else 'prev' end wk,
        split_part(c.qp->'skill_ids'->>0,'.',2) unit, c.qp->>'difficulty_id' level, count(*) n,
        round(percentile_cont(0.5) within group (order by (e.payload->>'answer_latency_ms')::int)) med_ms
        from public.chokomana_learning_events e
        join (select distinct on (entry_id) entry_id, payload qp from public.chokomana_learning_catalog
              where source_app='kotoba' and entry_type='question' order by entry_id, published_at desc) c on c.entry_id=e.question_id
        where e.profile_id=p_profile and e.source_app='kotoba' and e.event_type='response_submitted'
          and (e.payload->>'response_index')::int=1 and (e.payload->>'is_correct')::boolean
          and e.payload->>'answer_latency_ms' ~ '^[0-9]{1,9}$'
          and e.occurred_at>=p_now-interval '14 days' and e.occurred_at<p_now
        group by 1,2,3),
u0 as (select unit, count(*) n, count(*) filter (where is_correct) ok, count(*) filter (where occurred_at>=p_now-interval '7 days') n7,
        row_number() over (order by count(*) desc, unit) rk, count(*) filter (where not is_correct) ng from f group by unit),
u as (select u0.*, (ng>=5 and row_number() over (partition by ng>=5 order by rk)<=6) sel from u0),
fac as (select f.unit, f.factor, count(*) n, count(*) filter (where f.occurred_at>=p_now-interval '7 days') n7 from f join u using(unit) where u.sel and f.factor is not null group by 1,2),
ex as (select unit, factor, jsonb_agg(jsonb_build_object('word',word,'sub',sub,'evidence',evidence,'chosen',chosen_text,'correct',correct_text,'reason',reason,'question_id',question_id,'at',occurred_at) order by occurred_at desc) filter (where rn<=5) items
       from (select y.*, row_number() over (partition by y.unit,y.factor order by occurred_at desc) rn from (select distinct on (f.unit,f.factor,f.word) f.* from f join u using(unit) where u.sel and f.factor is not null order by f.unit,f.factor,f.word,f.occurred_at desc) y) z group by 1,2)
select jsonb_build_object(
 'generated_at', p_now, 'rule','kotoba-unit-diag-v3',
 'summary', (select jsonb_object_agg(k, jsonb_build_object('answers',n,'correct',ok,'units',units)) from summ),
 'read_aloud', (select jsonb_object_agg(case when v then 'voice' else 'text' end, jsonb_build_object('answers',n,'correct',ok)) from ra),
 -- 単元の名前は、アプリの画面と同じもの（教材の台帳の label）を渡す。レポート側で名前を決めない。
 'unit_labels', (select coalesce(jsonb_object_agg(split_part(entry_id,'.',2), label),'{}') from
   (select distinct on (entry_id) entry_id, payload->>'label' label from public.chokomana_learning_catalog
    where source_app='kotoba' and entry_type='skill' and entry_id ~ '^kotoba\.[a-z0-9_]+$' order by entry_id, published_at desc) l where label is not null),
 'effort', (select coalesce(jsonb_object_agg(wk, to_jsonb(eff) - 'wk'),'{}') from eff),
 'effort_cells', (select coalesce(jsonb_agg(to_jsonb(cells) order by wk, unit, level),'[]') from cells),
 'effort_speed', (select coalesce(jsonb_agg(to_jsonb(lat) order by wk, unit, level),'[]') from lat),
 'skills', (select coalesce(jsonb_agg(to_jsonb(sk) order by unit, sub, level),'[]') from sk),
 'read_aloud_paired', (select jsonb_build_object('questions',count(*),'voice',round(avg(v)*100),'text',round(avg(t)*100)) from pq),
 'period_start', to_char((p_now-interval '28 days') at time zone 'Asia/Tokyo','YYYY-MM-DD'), 'period_end', to_char(p_now at time zone 'Asia/Tokyo','YYYY-MM-DD'),
 'week_start', to_char((p_now-interval '7 days') at time zone 'Asia/Tokyo','YYYY-MM-DD'),
 'units', (select coalesce(jsonb_agg(jsonb_build_object('unit',u.unit,'answers',u.n,'correct',u.ok,'answers_7d',u.n7,
     'factors',(select coalesce(jsonb_agg(jsonb_build_object('factor',fac.factor,'n',fac.n,'n7',fac.n7) order by fac.n desc),'[]') from fac where fac.unit=u.unit),
     'examples',(select coalesce(jsonb_object_agg(ex.factor,ex.items),'{}') from ex where ex.unit=u.unit)) order by u.rk),'[]') from u where u.sel),
 'other_units', (select coalesce(jsonb_agg(jsonb_build_object('unit',unit,'answers',n,'correct',ok) order by rk),'[]') from u where not sel)) $function$;

revoke all on function public.cm_kotoba_weekly_report_v3(text,timestamptz) from public,anon,authenticated;
grant execute on function public.cm_kotoba_weekly_report_v3(text,timestamptz) to service_role;

-- どれが現役かを、データベースの関数の説明にも書いておく。
comment on function public.cm_kotoba_weekly_report_v3(text,timestamptz) is '国語つまずきレポート：現役（木曜の定期実行が呼ぶ）。控えは chokomana_kokugo_kotoba/db/kotoba_unit_diagnosis_v3.sql';
comment on function public.cm_kotoba_unit_facts_v3(text,timestamptz,timestamptz) is '国語つまずき判定：現役（cm_kotoba_weekly_report_v3 が使う）';
comment on function public.cm_kotoba_weekly_report_v2(text,timestamptz) is '国語つまずきレポート：予備（v3 が失敗したときだけ使う）。v3 が安定したら削除の候補';
comment on function public.cm_kotoba_unit_facts_v2(text,timestamptz,timestamptz) is '国語つまずき判定：予備（cm_kotoba_weekly_report_v2 が使う）。v3 が安定したら削除の候補';
comment on function public.cm_kotoba_weekly_report_v1(text,timestamptz) is '国語つまずきレポート：旧（どこからも呼ばれていない）。削除の候補';
comment on function public.cm_kotoba_unit_facts_v1(text,timestamptz,timestamptz) is '国語つまずき判定：旧（cm_kotoba_weekly_report_v1 だけが使う）。削除の候補';
