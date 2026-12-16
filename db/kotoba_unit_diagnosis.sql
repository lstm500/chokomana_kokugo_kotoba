-- 国語（ことば）単元別つまずき判定と週次レポート（2026-12-07、keewulninyoeylgflshb に適用済み。再現用の控え）
-- 単元ごとに頭の中で通る段階（脳内フロー）を決め、誤答が「どの段階で止まったか」を記録から判定する。
-- レポートPDF: chokomana_kanri/tools/kotoba_weekly_report.py

-- 単元ごとの脳内フローに沿って、誤答が「どの段階で止まったか」を判定する（rule: kotoba-unit-diag-v1）
create or replace function public.cm_kotoba_unit_facts_v1(p_profile text, p_from timestamptz, p_to timestamptz)
returns table(occurred_at timestamptz, unit text, sub text, word text, question_id text, is_correct boolean, read_aloud boolean,
 factor text, evidence text, chosen_text text, correct_text text, reason text)
language sql stable set search_path='' as $$
with base as (
 select e.occurred_at, e.attempt_id, e.question_id, e.payload p
 from public.chokomana_learning_events e
 where e.profile_id=p_profile and e.source_app='kotoba' and e.event_type='response_submitted'
   and (e.payload->>'response_index')::int=1 and coalesce(e.payload->>'assessment_method','automatic')='automatic'
   and e.occurred_at<p_to),
cat as (select distinct on (c.entry_id) c.entry_id, c.payload qp from public.chokomana_learning_catalog c
  where c.source_app='kotoba' and c.entry_type='question' and c.entry_id in (select question_id from base)
  order by c.entry_id, c.published_at desc),
r as (
 select b.occurred_at, b.attempt_id, b.question_id, b.p,
  split_part(c.qp->'skill_ids'->>0,'.',2) unit,
  coalesce(nullif(split_part(c.qp->'skill_ids'->>1,'.',3),''),'main') sub,
  c.qp->'content_snapshot'->>'word' word,
  coalesce((b.p->>'is_correct')::boolean,false) ok,
  coalesce(b.p->>'response_status'='dont_know',false) dk,
  (b.p->>'question_read_aloud')::boolean ra,
  coalesce(b.p->>'correct_choice_id', c.qp->'correct_answer_spec'->>'choice_id') cid
 from base b join cat c on c.entry_id=b.question_id),
w as (select r.*, t.tag, t.choice_text chosen, ct.choice_text correct_t,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.word=r.word and r2.ok and r2.occurred_at<r.occurred_at) ok_before,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.word=r.word and r2.ok and r2.sub='meaning') meaning_ok,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.word=r.word and r2.sub='meaning') meaning_seen,
   exists(select 1 from r r2 where r2.unit=r.unit and r2.word=r.word and r2.ok and r2.ra) ok_with_voice,
   (select a.payload->'result'->>'reason' from public.chokomana_learning_events a where a.profile_id=p_profile and a.source_app='kotoba'
     and a.attempt_id=r.attempt_id and a.event_type='learning_activity' and a.payload->>'activity_type'='reason_selected'
     and a.payload->'result'->>'response_id'=r.p->>'response_id' limit 1) reason
 from r
 left join public.chokomana_kotoba_choice_tags t on t.question_id=r.question_id and t.choice_id=r.p->'response_value'->>'choice_id'
 left join public.chokomana_kotoba_choice_tags ct on ct.question_id=r.question_id and ct.choice_id=r.cid
 where r.occurred_at>=p_from)
select w.occurred_at, w.unit, w.sub, w.word, w.question_id, w.ok, w.ra, f.factor, f.evidence,
 case when w.p->'response_value'->>'choice_id'='choice-none-of-these-v1' then 'どれでもない' else w.chosen end,
 case when w.cid='choice-none-of-these-v1' then 'どれでもない' else w.correct_t end,
 w.reason
from w cross join lateral (values (
 case when w.ok then null
  when w.ra is false and w.ok_with_voice and w.unit not in ('logic','reading','group') then 'text_barrier'
  when w.unit in ('idiom','proverb','fourchar') then
   case when w.dk then 'not_known'
        when w.sub='meaning' then case when w.ok_before then 'fading' else 'not_known' end
        when w.sub='scene' then case when w.meaning_ok then 'scene_link' when w.meaning_seen then 'not_known' else 'scene_link' end
        when w.sub='cloze' then case when w.meaning_ok then 'form_vague' when w.meaning_seen then 'not_known' else 'form_vague' end
        else 'not_known' end
  when w.unit in ('opposite','synonym') then
   case when w.dk then 'not_known' when w.tag='meaning_link' then 'axis_swap' when w.tag='shape_similar' then 'shape'
        when w.ok_before then 'fading' else 'not_known' end
  when w.unit='usage' then case when w.tag='meaning_link' then 'reverse' else 'context' end
  when w.unit in ('wago','threechar','meaning') then case when w.ok_before and not w.dk then 'fading' else 'not_known' end
  when w.unit='reading' then 'reading_'||w.sub
  when w.unit='logic' then 'logic_'||case
    when w.sub in ('logic_21','logic_17','logic_30','logic_09','logic_12','logic_19') then 'refer'
    when w.sub in ('logic_36','logic_26','logic_22','logic_15','logic_14','logic_04') then 'order'
    when w.sub in ('logic_27','logic_07','logic_25','logic_24','logic_33','logic_03','logic_18','logic_31','logic_32') then 'rule'
    when w.sub in ('logic_01','logic_08','logic_34','logic_35') then 'all_some'
    when w.sub in ('logic_02','logic_10','logic_20','logic_11','logic_29') then 'narrow'
    else 'cause' end
  else 'pending' end,
 case when w.ok then null
  when w.ra is false and w.ok_with_voice then '読み上げありでは正解'
  when w.dk then '「わからない」を選んだ'
  when w.unit in ('idiom','proverb','fourchar') and w.sub in ('scene','cloze') then
    case when w.meaning_ok then '意味○→'||case w.sub when 'scene' then '場面×' else '穴埋め×' end
         when w.meaning_seen then '意味も×' else '意味は未出題' end
  when w.tag in ('meaning_link','shape_similar') then '「'||coalesce(w.chosen,'')||'」を選んだ'
  when w.ok_before then '前は正解'
  when w.unit='usage' then '前後とつながらない言葉'
  when w.unit not in ('logic','reading','group','usage') then 'この言葉で正解なし'
  else null end)) f(factor,evidence)
order by w.occurred_at $$;
revoke all on function public.cm_kotoba_unit_facts_v1(text,timestamptz,timestamptz) from public,anon,authenticated;
grant execute on function public.cm_kotoba_unit_facts_v1(text,timestamptz,timestamptz) to service_role;

-- 国語（ことば）週次レポート用JSON（直近7日・前の7日・診断は直近28日、上位2単元）
create or replace function public.cm_kotoba_weekly_report_v1(p_profile text, p_now timestamptz default now())
returns jsonb language sql stable set search_path to '' as $$
-- 単元はアプリのメニュー（種類×難易度。例：反対語・中級）ごとに分ける。アプリで一時停止中のメニュー（is_active=false）は単元の一覧に出さない。
with f0 as (select * from public.cm_kotoba_unit_facts_v1(p_profile, p_now-interval '28 days', p_now)),
qm as (select distinct on (c.entry_id) c.entry_id qid, c.payload->'menu_ids'->>0 menu_id from public.chokomana_learning_catalog c
       where c.source_app='kotoba' and c.entry_type='question' and c.entry_id in (select question_id from f0) order by c.entry_id, c.published_at desc),
mm as (select distinct on (c.entry_id) c.entry_id menu_id, c.payload->>'label' label, coalesce((c.payload->>'is_active')::boolean,true) active
       from public.chokomana_learning_catalog c where c.source_app='kotoba' and c.entry_type='menu' order by c.entry_id, c.published_at desc),
f as (select f0.*, coalesce(qm.menu_id,'kotoba.'||f0.unit) menu, mm.label, coalesce(mm.active,true) active
      from f0 left join qm on qm.qid=f0.question_id left join mm on mm.menu_id=qm.menu_id),
wk as (select case when occurred_at>=p_now-interval '7 days' then 'this' when occurred_at>=p_now-interval '14 days' then 'prev' end k, * from f),
summ as (select k, count(*) n, count(*) filter (where is_correct) ok, count(distinct menu) units from wk where k is not null group by k),
ra as (select read_aloud v, count(*) n, count(*) filter (where is_correct) ok from f where read_aloud is not null group by 1),
u0 as (select menu, min(unit) unit, min(label) label, count(*) n, count(*) filter (where is_correct) ok, count(*) filter (where occurred_at>=p_now-interval '7 days') n7,
        row_number() over (order by count(*) desc, menu) rk, count(*) filter (where not is_correct) ng from f where active group by menu),
u as (select u0.*, (ng>=5 and row_number() over (partition by ng>=5 order by rk)<=6) sel from u0),
fac as (select f.menu, f.factor, count(*) n, count(*) filter (where f.occurred_at>=p_now-interval '7 days') n7 from f join u using(menu) where u.sel and f.factor is not null group by 1,2),
ex as (select menu, factor, jsonb_agg(jsonb_build_object('word',word,'sub',sub,'evidence',evidence,'chosen',chosen_text,'correct',correct_text,'reason',reason) order by occurred_at desc) filter (where rn<=3) items
       from (select y.*, row_number() over (partition by y.menu,y.factor order by occurred_at desc) rn from (select distinct on (f.menu,f.factor,f.word) f.* from f join u using(menu) where u.sel and f.factor is not null order by f.menu,f.factor,f.word,f.occurred_at desc) y) z group by 1,2)
select jsonb_build_object(
 'generated_at', p_now, 'rule','kotoba-unit-diag-v1', 'unit_basis','menu',
 'summary', (select jsonb_object_agg(k, jsonb_build_object('answers',n,'correct',ok,'units',units)) from summ),
 'read_aloud', (select jsonb_object_agg(case when v then 'voice' else 'text' end, jsonb_build_object('answers',n,'correct',ok)) from ra),
 'period_start', to_char((p_now-interval '28 days') at time zone 'Asia/Tokyo','YYYY-MM-DD'), 'period_end', to_char(p_now at time zone 'Asia/Tokyo','YYYY-MM-DD'),
 'week_start', to_char((p_now-interval '7 days') at time zone 'Asia/Tokyo','YYYY-MM-DD'),
 'units', (select coalesce(jsonb_agg(jsonb_build_object('unit',u.unit,'menu_id',u.menu,'label',u.label,'answers',u.n,'correct',u.ok,'answers_7d',u.n7,
     'factors',(select coalesce(jsonb_agg(jsonb_build_object('factor',fac.factor,'n',fac.n,'n7',fac.n7) order by fac.n desc),'[]') from fac where fac.menu=u.menu),
     'examples',(select coalesce(jsonb_object_agg(ex.factor,ex.items),'{}') from ex where ex.menu=u.menu)) order by u.rk),'[]') from u where u.sel),
 'other_units', (select coalesce(jsonb_agg(jsonb_build_object('unit',unit,'menu_id',menu,'label',label,'answers',n,'correct',ok) order by rk),'[]') from u where not sel)) $$;
revoke all on function public.cm_kotoba_weekly_report_v1(text,timestamptz) from public,anon,authenticated;
grant execute on function public.cm_kotoba_weekly_report_v1(text,timestamptz) to service_role;
