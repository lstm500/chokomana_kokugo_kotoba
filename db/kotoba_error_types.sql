-- ことば：ミスの種類の推定（2026-12-07、v2：全単元共通の5分類。「その他」をなくした）
-- 分類：わからない／似た言葉と取りちがえた（札が意味・形）／決まった言い方を覚えていない（穴埋め）／場面・文に当てはめられない（場面・使い方・読解・論理）／意味を知らない（残り）
-- 対象: keewulninyoeylgflshb（適用済み）。この内容は再現用の控え。
-- 選択肢の札は tools/kotoba_choice_tags.py で作り、chokomana_kotoba_choice_tags に登録する。
-- 札: correct / meaning_link（意味が近い・反対の言葉）/ shape_similar（形が似た言葉）/ other

create table if not exists public.chokomana_kotoba_choice_tags(
 question_id text not null, choice_id text not null, choice_text text not null,
 tag text not null check (tag in ('correct','meaning_link','shape_similar','other')),
 rule_version text not null default 'kotoba-choice-tags-v1',
 primary key(question_id,choice_id));
alter table public.chokomana_kotoba_choice_tags enable row level security;
revoke all on public.chokomana_kotoba_choice_tags from anon,authenticated;
grant all on public.chokomana_kotoba_choice_tags to service_role;

create or replace function public.cm_kotoba_error_label(p_type text) returns text language sql immutable set search_path='' as $$
 select case p_type
  when 'dont_know' then 'わからない'
  when 'confused' then '似た言葉と取りちがえた'
  when 'meaning' then '意味を知らない'
  when 'apply' then '場面・文に当てはめられない'
  when 'recall' then '決まった言い方を覚えていない'
  else 'その他' end $$;

-- 誤答1件ごとの推定（最初の回答だけ、自動採点の問題だけ）。理由ボタンの答えは reason 列。
create or replace function public.cm_kotoba_error_facts_v1(p_profile text, p_from timestamptz default now()-interval '28 days', p_to timestamptz default now())
returns table(occurred_at timestamptz, attempt_id uuid, category_id text, difficulty_id text, question_id text, word text,
 chosen_text text, correct_text text, error_type text, error_label text, read_aloud boolean, input_method text, reason text)
language sql stable set search_path='' as $$
 with r as (
  select e.occurred_at, e.attempt_id, e.question_id, e.payload p
  from public.chokomana_learning_events e
  where e.profile_id=p_profile and e.source_app='kotoba' and e.event_type='response_submitted'
    and (e.payload->>'response_index')::int=1 and coalesce(e.payload->>'assessment_method','automatic')='automatic'
    and e.occurred_at>=p_from and e.occurred_at<p_to
    and (e.payload->>'is_correct'='false' or e.payload->>'response_status'='dont_know')),
 q as (select distinct on (c.entry_id) c.entry_id, c.payload qp from public.chokomana_learning_catalog c
       where c.source_app='kotoba' and c.entry_type='question' and c.entry_id in (select question_id from r)
       order by c.entry_id, c.published_at desc)
 select r.occurred_at, r.attempt_id,
  split_part(q.qp->'skill_ids'->>0,'.',2), q.qp->>'difficulty_id', r.question_id,
  q.qp->'content_snapshot'->>'word',
  case when r.p->'response_value'->>'choice_id'='choice-none-of-these-v1' then 'どれでもない' else t.choice_text end,
  case when r.p->>'correct_choice_id'='choice-none-of-these-v1' then 'どれでもない' else ct.choice_text end,
  x.typ, public.cm_kotoba_error_label(x.typ),
  (r.p->>'question_read_aloud')::boolean, r.p->>'input_method',
  coalesce((select a.payload->'result'->>'reason' from public.chokomana_learning_events a
            where a.profile_id=p_profile and a.source_app='kotoba' and a.attempt_id=r.attempt_id
              and a.event_type='learning_activity' and a.payload->>'activity_type'='reason_selected'
              and a.payload->'result'->>'response_id'=r.p->>'response_id' limit 1),
           r.p->'reason_response'->>'reason')
 from r
 left join q on q.entry_id=r.question_id
 left join public.chokomana_kotoba_choice_tags t on t.question_id=r.question_id and t.choice_id=r.p->'response_value'->>'choice_id'
 left join public.chokomana_kotoba_choice_tags ct on ct.question_id=r.question_id
      and ct.choice_id=coalesce(r.p->>'correct_choice_id', q.qp->'correct_answer_spec'->>'choice_id')
 cross join lateral (select case
   when r.p->>'response_status'='dont_know' then 'dont_know'
   when t.tag in ('meaning_link','shape_similar') then 'confused'
   when split_part(q.qp->'skill_ids'->>1,'.',3)='cloze' then 'recall'
   when split_part(q.qp->'skill_ids'->>1,'.',3)='scene' or split_part(q.qp->'skill_ids'->>0,'.',2) in ('usage','reading','logic') then 'apply'
   else 'meaning' end typ) x
 order by r.occurred_at $$;
revoke all on function public.cm_kotoba_error_facts_v1(text,timestamptz,timestamptz) from public,anon,authenticated;
grant execute on function public.cm_kotoba_error_facts_v1(text,timestamptz,timestamptz) to service_role;
