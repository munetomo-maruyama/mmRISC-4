#!/usr/bin/env python3
#---------------------------------------------------------------------------
# record_prompt.py : keep Doc/PROMPT_J.md (mmRISC-4), the author's prompts and Claude
# Code's answers
#
#   record_prompt.py           UserPromptSubmit hook: append the prompt, with
#                              the time in JST, as the next numbered entry
#   record_prompt.py answer    Stop hook: put the last answer of the turn
#                              under the entry of the prompt it answers
#
# Both read the hook's JSON from stdin (.claude/settings.local.json).
# Messages of the system (task notifications, reminders, the summary of a
# compaction) are skipped; a command typed in the shell mode (!) is marked. A turn
# that is continued by a background job ends again later; its answer is then
# appended to the same entry as a continuation (the first answer is kept). Never blocks anything: any error is ignored.
# The English translation (Doc/PROMPT.md) is added by Claude Code itself: a
# prompt in the same turn, an answer at the start of the next turn (a hook
# cannot translate, and the answer is the last thing written in a turn).
# The answer is read 5 s after the Stop event by a detached child: the last
# text of the turn may not be in the transcript when the event comes.
# A message sent while a turn is running also comes as a prompt; it is marked
# "(作業中に送信)" by hand.
#
# Also imported by the one-off backfill of the entries before the hooks.
#---------------------------------------------------------------------------
import datetime
import json
import os
import re
import sys
import time
import zoneinfo

JST = zoneinfo.ZoneInfo('Asia/Tokyo')
HEADER = """# mmRISC-4 プロンプトと回答の記録

作者がClaude Codeに入力したプロンプトと、それへのClaude Codeの回答を、入力した日時(JST)の順に記録する。2026-12-06 23:06の最初のプロンプトから。

- プロンプト: 3番(2026-12-06 23:43)まではセッションの記録から書き起こし、それ以降はClaude Codeのフック(`.claude/hooks/record_prompt.py`)が入力のたびに追記する。本文は入力のまま(貼り付けの印は外す。添付ファイルは`@パス`の形で残る)。システムからの通知(バックグラウンド処理の完了など)は含めない。
- 回答: そのプロンプトへのターンでClaude Codeが最後に書いた回答。バックグラウンド処理の完了で続いたターンの回答は「続き」として後ろに足す。2番まではセッションの記録から書き起こし、それ以降は同じスクリプトがターンの終わりに書き込む(Stopフック)。見出しは2段下げ、リンクはこのファイルからの相対パスに直してある。作業途中の短い経過報告やツールの出力は含めない。
- 「(ボタン)」は、Claude Codeが提示した次の作業の選択肢から送信したもの(文面はClaude Codeが用意したもの)。
- 「(シェル)」は、シェルモード(`!`)で入力したコマンドとその出力。
- 英訳は`PROMPT.md`。プロンプトは同じターンのうちに、回答は次のターンの初めに、Claude Codeが訳して追記する。
"""
ANS_LABEL = '**Claude Codeの回答**'


def unpaste(text):
    """the prompt without the marks the app puts around pasted text"""
    t = re.sub(r'</?pasted_content[^>]*>', '', text)
    return t.strip('\n')


def skip(text):
    t = text.lstrip()
    return not t or t.startswith('<task-notification>') or t.startswith('<system-reminder>') \
        or t.startswith('[Request interrupted')


def append_entry(path, when, text, note=''):
    if not os.path.exists(path):
        with open(path, 'w', encoding='utf-8') as f:
            f.write(HEADER)
    with open(path, encoding='utf-8') as f:
        n = len(re.findall(r'^## \d+\. ', f.read(), flags=re.M)) + 1
    fence = '```'
    while fence in text:
        fence += '`'
    stamp = when.astimezone(JST).strftime('%Y-%m-%d %H:%M:%S JST')
    with open(path, 'a', encoding='utf-8') as f:
        f.write(f'\n## {n}. {stamp}{note}\n\n{fence}text\n{text.rstrip()}\n{fence}\n')


def format_answer(text):
    """headings two levels down; links relative to Doc/ (answers link from the
    repository root)"""
    out, fence = [], False
    for line in text.rstrip().split('\n'):
        if line.lstrip().startswith('```'):
            fence = not fence
        elif not fence and re.match(r'#{1,4} ', line):
            line = '##' + line
        out.append(line)
    s = '\n'.join(out)

    def link(m):
        t = m.group(2)
        if re.match(r'(https?:|mailto:|#)', t):
            return m.group(0)
        t = re.sub(r'^\.\./mmRISC-4/', '', t)
        return f'{m.group(1)}(../{t})'
    return re.sub(r'(\[[^\]]*\])\(([^)\s]+)\)', link, s)


def entry_spans(s):
    """(number, start, end, prompt text) of every entry"""
    heads = [m for m in re.finditer(r'^## (\d+)\. ', s, flags=re.M)]
    spans = []
    for k, m in enumerate(heads):
        end = heads[k + 1].start() if k + 1 < len(heads) else len(s)
        body = s[m.start():end]
        pm = re.search(r'^(`{3,})text\n(.*?)\n\1$', body, flags=re.S | re.M)
        spans.append((int(m.group(1)), m.start(), end, pm.group(2) if pm else ''))
    return spans


ANS_MORE = '**Claude Codeの回答(続き: バックグラウンド処理のあとのターン)**'


def set_answer(path, prompt, answer):
    """put the answer under the latest entry whose prompt is `prompt`. A turn
    continued by a background job (no new prompt) ends again: its answer is
    appended as a continuation, so the first answer is kept; the same answer
    twice is written once."""
    with open(path, encoding='utf-8') as f:
        s = f.read()
    want = prompt.strip()
    for num, a, b, p in reversed(entry_spans(s)):
        if p.strip() == want:
            break
    else:
        return False
    body = s[a:b]
    text = format_answer(answer)
    olds = re.findall(r'<!-- answer -->\n.*?\n\n(.*?)\n<!-- /answer -->', body, flags=re.S)
    if olds and olds[-1].strip() == text.strip():
        return True
    label = ANS_MORE if olds else ANS_LABEL
    body = body.rstrip('\n') + f'\n\n<!-- answer -->\n{label}\n\n{text}\n<!-- /answer -->\n'
    if b < len(s):
        body += '\n'
    with open(path, 'w', encoding='utf-8') as f:
        f.write(s[:a] + body + s[b:])
    return True


def last_turn(transcript):
    """the last prompt of the author in the transcript, and the last answer
    text after it"""
    prompt, answer = None, None
    with open(transcript, encoding='utf-8') as f:
        for line in f:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            c = e.get('message', {}).get('content')
            # the summary written when the conversation is compacted is not a
            # prompt: the turn it falls in still answers the prompt before it
            if e.get('type') == 'user' and not e.get('isMeta') and not e.get('isCompactSummary'):
                texts = [c] if isinstance(c, str) else \
                    [b.get('text', '') for b in (c or []) if isinstance(b, dict) and b.get('type') == 'text']
                for t in texts:
                    if not skip(t):
                        prompt, answer = unpaste(t), None
            elif e.get('type') == 'assistant' and prompt is not None:
                for b in (c or []):
                    if isinstance(b, dict) and b.get('type') == 'text' and b['text'].strip():
                        answer = b['text']
    return prompt, answer


def main():
    try:
        data = json.load(sys.stdin)
        root = os.environ.get('CLAUDE_PROJECT_DIR') or data.get('cwd') or '.'
        path = os.path.join(root, 'Doc', 'PROMPT_J.md')
        if len(sys.argv) > 1 and sys.argv[1] == 'answer':
            # the turn's last text can reach the transcript after the Stop event:
            # read it a few seconds later, in a detached child (the hook returns at once)
            if os.fork() != 0:
                return
            os.setsid()
            time.sleep(5)
            prompt, answer = last_turn(data['transcript_path'])
            if prompt and answer:
                set_answer(path, prompt, answer)
            os._exit(0)
        text = unpaste(data.get('prompt') or '')
        if skip(text):
            return
        note = ' (シェル)' if text.lstrip().startswith('<bash-input>') else ''
        append_entry(path, datetime.datetime.now(JST), text, note)
    except Exception:
        pass


if __name__ == '__main__':
    main()
