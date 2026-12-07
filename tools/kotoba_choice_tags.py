"""ことばの「まちがい選択肢」に種類の札を付け、JSONで出力する（rule: kotoba-choice-tags-v1）。

使い方: python tools/kotoba_choice_tags.py app.py > tags.json
出力の各行 {question_id, choice_id, choice_text, tag} を chokomana_kotoba_choice_tags へ登録する。
問題を追加・変更したときに実行し直す。
"""
import base64, collections, json, re, sys, zlib
from pathlib import Path

app = Path(sys.argv[1] if len(sys.argv) > 1 else 'app.py')
src = app.read_text(encoding='utf-8')

def blob(name):
    m = re.search(name + r" = json\.loads\(zlib\.decompress\(base64\.b64decode\('([^']+)'\)\)\)", src)
    return json.loads(zlib.decompress(base64.b64decode(m.group(1))).decode())

rows = blob('CATALOG_ROWS') + blob('CATALOG_SUPPLEMENT_ROWS')
qs = {r['payload']['question_id']: r['payload'] for r in rows if r['entry_type'] == 'question'}

# 表示用の「選択肢の文字 → choice_id」はフロントエンド側にある
start = src.index('PACKED_HTML = ('); end = src.index('\n\nclass SaveConflict')
ns = {'__file__': str(app)}
exec('import base64\nfrom pathlib import Path\n' + src[start:end], ns)
fe = zlib.decompress(base64.b64decode(ns['PACKED_HTML'])).decode()
meta = {}
dec = json.JSONDecoder()
for m in re.finditer(r'(CM_QUESTION_META\s*=|Object\.assign\(CM_QUESTION_META,)\s*', fe):
    meta.update(dec.raw_decode(fe[m.end():])[0])

i = src.index('KOTOBA_NONE_DISTRACTORS = {'); j = src.index('}', i)
extra = eval(src[i + len('KOTOBA_NONE_DISTRACTORS = '):j + 1])

def plain(s): return re.sub(r'\[\[([^|\]]+)\|[^\]]+\]\]', r'\1', s or '')
KAN = re.compile(r'[一-鿿々]')
STOP = set('をがはにでとのへもやるいうくすつたてだなかしれ')
WORDS = {'opposite', 'synonym', 'usage', 'idiom', 'proverb', 'fourchar', 'threechar', 'wago'}
DEFS = {'meaning', 'group'}

pairs = collections.defaultdict(set)  # 類義・反対の組
for q in qs.values():
    s = q['content_snapshot']
    if q['skill_ids'][0] in ('kotoba.synonym', 'kotoba.opposite') and s.get('answer') and s.get('word'):
        a, w = plain(s['answer']), plain(s['word']); pairs[w].add(a); pairs[a].add(w)

def kana_overlap(a, b):
    a = re.sub(r'[\s、。「」（）・]', '', a); b = re.sub(r'[\s、。「」（）・]', '', b)
    return any(a[k:k+2] in b and not set(a[k:k+2]) <= STOP for k in range(len(a) - 1))

def shape(c, refs):
    for r in refs:
        if not r or c == r: continue
        if set(KAN.findall(c)) & set(KAN.findall(r)): return True
        if len(c) <= 12 and len(r) <= 12 and kana_overlap(c, r): return True
    return False

def jacc(a, b):
    A = {a[i:i+2] for i in range(len(a) - 1)}; B = {b[i:i+2] for i in range(len(b) - 1)}
    return len(A & B) / len(A | B) if A | B else 0

out = {}
for leg, m in meta.items():
    q = qs.get(m['question_id'])
    if not q or not m.get('choices'): continue
    sk = q['skill_ids'][0].split('.')[1]; s = q['content_snapshot']
    word, ans = plain(s.get('word')), plain(s.get('answer'))
    correct = q['correct_answer_spec'].get('choice_id')
    items = list(m['choices'].items())
    if leg in extra: items.append((extra[leg], 'choice-extra-distractor-v1'))
    for text, cid in items:
        t = plain(text)
        if cid == correct: tag = 'correct'
        elif t in pairs.get(word, ()) or t in pairs.get(ans, ()): tag = 'meaning_link'
        elif sk in WORDS and len(t) <= 8 and shape(t, [word, ans]): tag = 'shape_similar'
        elif sk in DEFS and jacc(t, ans) >= 0.3: tag = 'meaning_link'
        else: tag = 'other'
        out[(m['question_id'], cid)] = {'question_id': m['question_id'], 'choice_id': cid, 'choice_text': t, 'tag': tag}

json.dump(list(out.values()), sys.stdout, ensure_ascii=False)
