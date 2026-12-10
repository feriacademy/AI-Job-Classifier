#!/usr/bin/env python3
"""Classify job workplace arrangement via Ollama."""

import hashlib
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent / 'lib'))

from csv_line import parse_line, write_line  # noqa: E402
from text_norm import norm  # noqa: E402
from cache import Cache  # noqa: E402
from ollama import chat  # noqa: E402

USAGE = ('Usage: guess-wp.py -url URL -m MODEL -e EXAMPLES -w WORKPLACE '
         '-p PROMPT [-db CACHE] < jobs.csv\n')

REPO_ROOT = Path(__file__).resolve().parents[2]


def parse_args(argv):
    opts = {
        'model': None, 'url': None, 'examples': None, 'workplace': None,
        'prompt': None, 'db': '', 'tc': 4, 'lc': 8, 'rc': 9, 'wc': 10,
    }
    flags = {
        '-m': 'model', '-url': 'url', '-e': 'examples', '-w': 'workplace',
        '-p': 'prompt', '-db': 'db', '-tc': 'tc', '-lc': 'lc',
        '-rc': 'rc', '-wc': 'wc',
    }
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in flags and i + 1 < len(argv):
            opts[flags[arg]] = argv[i + 1]
            i += 2
        else:
            i += 1
    for key in ('tc', 'lc', 'rc', 'wc'):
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


def loc_text(title, location, is_remote, workplace_type):
    return (f'Title: {title}\nLocation: {location}\n'
            f'isRemote: {is_remote}\nworkplaceType: {workplace_type}')


def system_prompt(prompt, workplace):
    arrangements = ', '.join(workplace.get('arrangements', []))
    scopes = '\n'.join(
        f"  - {k}: {workplace['scopes'][k].get('description', '')}"
        for k in sorted(workplace.get('scopes', {}))
    )
    regions = ', '.join(sorted(workplace.get('regions', {})))
    extra = '\n'.join([
        f'Allowed arrangements: {arrangements}',
        'Allowed scopes:',
        scopes,
        f'Allowed region names: {regions}',
        'For countries, use ISO 3166-1 alpha-2 codes (US, DE, IN, ...).',
    ])
    return [{'role': 'system', 'content': prompt + '\n\n' + extra}]


def create_examples(examples):
    messages = []
    for example in examples:
        if not isinstance(example, dict):
            continue
        messages.append({
            'role': 'user',
            'content': loc_text(
                example.get('title', ''),
                example.get('location', ''),
                example.get('isRemote', ''),
                example.get('workplaceType', ''),
            ),
        })
        messages.append({
            'role': 'assistant',
            'content': json.dumps({
                'reason': example.get('reason', ''),
                'arrangement': example.get('arrangement', 'unknown'),
                'scope': example.get('scope', 'unknown'),
                'countries': example.get('countries', []),
                'regions': example.get('regions', []),
            }),
        })
    return messages


def create_schema(workplace):
    return {
        'type': 'object',
        'properties': {
            'reason': {'type': 'string'},
            'arrangement': {'type': 'string',
                            'enum': workplace.get('arrangements', [])},
            'scope': {'type': 'string',
                      'enum': sorted(workplace.get('scopes', {}))},
            'countries': {'type': 'array',
                          'items': {'type': 'string'}},
            'regions': {'type': 'array',
                        'items': {'type': 'string',
                                  'enum': sorted(workplace.get('regions', {}))}},
        },
        'required': ['reason', 'arrangement', 'scope', 'countries', 'regions'],
    }


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    opts = parse_args(argv)
    if not all([opts['model'], opts['url'], opts['examples'],
                opts['workplace'], opts['prompt']]):
        sys.stderr.write(USAGE)
        return 1

    examples = read_json(opts['examples'])
    workplace = read_json(opts['workplace'])
    prompt = read_text(opts['prompt'])

    if not isinstance(examples, list):
        sys.stderr.write(f"{opts['examples']} must contain a JSON array\n")
        return 1
    if not isinstance(workplace, dict):
        sys.stderr.write(f"{opts['workplace']} must contain a JSON object\n")
        return 1

    cache = Cache(
        kind='loc', nkeys=4, nvals=5,
        path=opts['db'],
        model=opts['model'],
        prompt_path=rel_to_root(opts['prompt']),
        prompt_hash=slurp_hash(opts['prompt']),
        examples_path=rel_to_root(opts['examples']),
        examples_hash=slurp_hash(opts['examples']),
    )

    schema = create_schema(workplace)
    messages = system_prompt(prompt, workplace)
    messages.extend(create_examples(examples))

    sys.stdin.reconfigure(encoding='utf-8')  # type: ignore
    sys.stdout.reconfigure(encoding='utf-8')  # type: ignore

    misses = 0
    for line in sys.stdin:
        clean = line.rstrip('\r\n')
        if clean == '':
            continue
        missed = False
        try:
            row = parse_line(clean)

            title = row[opts['tc']] if opts['tc'] < len(row) else ''
            location = row[opts['lc']] if opts['lc'] < len(row) else ''
            is_remote = row[opts['rc']] if opts['rc'] < len(row) else ''
            workplace_type = row[opts['wc']] if opts['wc'] < len(row) else ''

            hit = cache.get(title, location, is_remote, workplace_type)
            if hit:
                countries = hit[2].split(',') if hit[2] else []
                regions = hit[3].split(',') if hit[3] else []
                arrangement, scope, reason = hit[0], hit[1], hit[4]
            else:
                payload = {
                    'model': opts['model'],
                    'messages': messages + [{
                        'role': 'user',
                        'content': loc_text(title, location, is_remote,
                                            workplace_type),
                    }],
                    'format': schema,
                    'stream': False,
                    'think': False,
                    'options': {
                        'temperature': 0, 'num_ctx': 4096, 'num_predict': 300,
                    },
                }
                result = chat(opts['url'], payload)
                arrangement = norm(result.get('arrangement', 'unknown'))
                scope = norm(result.get('scope', 'unknown'))
                countries = result.get('countries', [])
                regions = result.get('regions', [])
                reason = result.get('reason', '')

                # Drop anything invented that isn't in workplace.json.
                known_countries = workplace.get('countries', {})
                known_regions = workplace.get('regions', {})
                countries = [c for c in countries if c in known_countries]
                regions = [r for r in regions if r in known_regions]

                cache.set(title, location, is_remote, workplace_type,
                          arrangement, scope,
                          ','.join(countries), ','.join(regions), reason)
                missed = True

            sys.stdout.write(write_line(
                row + [arrangement, scope, ','.join(countries),
                       ','.join(regions), reason]
            ))
            sys.stdout.flush()
        except Exception as exc:
            sys.stderr.write(f'Error processing line: {exc}\n')
            sys.stdout.write(line)
            continue  # Perl 'next': skip the pacing check on error
        if missed:
            misses += 1
            if misses % 10 == 0:
                time.sleep(60)
    sys.stdout.flush()
    return 0


if __name__ == '__main__':
    sys.exit(main())
