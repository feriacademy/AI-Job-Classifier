#!/usr/bin/env python3
"""Classify job department via Ollama."""

import hashlib
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from csv_line import parse_line, write_line  # noqa: E402
from text_norm import norm  # noqa: E402
from cache import DepCache  # noqa: E402
from ollama import chat  # noqa: E402

USAGE = ("Usage: guess-dep.py -url 'http://localhost:11434/api/chat' "
         '-m model -e examples.json -d departments.json -p prompt.md '
         '[-db CACHE] < jobs.csv\n')

REPO_ROOT = Path(__file__).resolve().parents[2]


def parse_args(argv):
    opts = {
        'model': None, 'url': None, 'examples': None, 'departments': None,
        'prompt': None, 'db': '', 'tc': 4, 'dc': 5, 'rc': 6,
    }
    flags = {
        '-m': 'model', '-url': 'url', '-e': 'examples', '-d': 'departments',
        '-p': 'prompt', '-db': 'db', '-tc': 'tc', '-dc': 'dc', '-rc': 'rc',
    }
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in flags and i + 1 < len(argv):
            opts[flags[arg]] = argv[i + 1]
            i += 2
        else:
            i += 1
    # 1-based CLI columns -> 0-based indexes
    for key in ('tc', 'dc', 'rc'):
        opts[key] = int(opts[key]) - 1
    return opts


def read_text(path):
    return Path(path).read_text(encoding='utf-8')


def read_json(path):
    return json.loads(read_text(path))


def slurp_hash(path):
    return hashlib.sha1(Path(path).read_bytes()).hexdigest()


def rel_to_root(path):
    root = REPO_ROOT.resolve()
    abs_path = Path(path).resolve()
    try:
        return abs_path.relative_to(root).as_posix()
    except ValueError:
        return str(abs_path)


def job_text(title, department, team):
    return f'Title: {title}\nDepartment: {department}\nTeam: {team}'


def system_prompt(prompt, departments):
    groups_str = '\n'.join(
        f'- {norm(k)}: "{v}"' for k, v in departments.items()
    )
    return [{
        'role': 'system',
        'content': prompt + '\n\nGroups:\n' + groups_str,
    }]


def create_examples(examples):
    messages = []
    for example in examples:
        if not isinstance(example, dict):
            continue
        messages.append({
            'role': 'user',
            'content': job_text(
                example.get('title', ''),
                example.get('department', ''),
                example.get('team', ''),
            ),
        })
        messages.append({
            'role': 'assistant',
            'content': json.dumps({
                'reason': example.get('reason', ''),
                'group': example.get('group', 'unclassified'),
            }),
        })
    return messages


def create_schema(departments):
    return {
        'type': 'object',
        'properties': {
            'reason': {'type': 'string'},
            'group': {'type': 'string',
                      'enum': [norm(k) for k in departments]},
        },
        'required': ['reason', 'group'],
    }


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    opts = parse_args(argv)
    if not all([opts['model'], opts['url'], opts['examples'],
                opts['departments'], opts['prompt']]):
        sys.stderr.write(USAGE)
        return 1

    examples = read_json(opts['examples'])
    departments = read_json(opts['departments'])
    prompt = read_text(opts['prompt'])

    if not isinstance(examples, list):
        sys.stderr.write(f"{opts['examples']} must contain a JSON array\n")
        return 1
    if not isinstance(departments, dict):
        sys.stderr.write(f"{opts['departments']} must contain a JSON object\n")
        return 1

    cache = DepCache(
        path=opts['db'],
        model=opts['model'],
        prompt_path=rel_to_root(opts['prompt']),
        prompt_hash=slurp_hash(opts['prompt']),
        examples_path=rel_to_root(opts['examples']),
        examples_hash=slurp_hash(opts['examples']),
    )

    departments['unclassified'] = []
    dep_slugs = {norm(k) for k in departments}
    schema = create_schema(departments)
    messages = system_prompt(prompt, departments)
    messages.extend(create_examples(examples))

    sys.stdin.reconfigure(encoding='utf-8')  # type: ignore
    sys.stdout.reconfigure(encoding='utf-8')  # type: ignore

    count = 1  # Perl parity: initial value 1, incremented per cache miss
    for line in sys.stdin:
        clean = line.rstrip('\r\n')
        if clean == '':
            continue
        try:
            row = parse_line(clean)

            title = row[opts['tc']] if opts['tc'] < len(row) else ''
            department = row[opts['dc']] if opts['dc'] < len(row) else ''
            team = row[opts['rc']] if opts['rc'] < len(row) else ''

            hit = cache.get(title, department, team)
            if hit:
                group, reason = hit
            else:
                payload = {
                    'model': opts['model'],
                    'messages': messages + [{
                        'role': 'user',
                        'content': job_text(title, department, team),
                    }],
                    'format': schema,
                    'stream': False,
                    'think': False,
                    'options': {
                        'temperature': 0, 'num_ctx': 2048, 'num_predict': 150,
                    },
                }
                result = chat(opts['url'], payload, no_content_status=True)
                group = result.get('group', '')
                reason = result.get('reason', '')
                # Normalize enum field for slug-safe matching; keep reason as-is
                group = norm(result.get('group', '')) if result.get('group') else ''
                reason = result.get('reason', '')
                cache.set(title, department, team, group, reason)
                count += 1

            if group not in dep_slugs or reason == '':
                raise ValueError(
                    f'Model returned an unknown group: {group} '
                    f'or empty reason: {reason}'
                )
            sys.stdout.write(write_line(row + [group, reason]))
            sys.stdout.flush()
        except Exception as exc:
            sys.stderr.write(f'Error processing line: {exc}\n')
            sys.stdout.write(line)
            continue  # Perl 'next': skip the pacing check on error
        if count % 10 == 0:
            time.sleep(60)
    sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())
