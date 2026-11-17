#!/usr/bin/env python3
"""Seed HES technical/billing skills and link each HESQA26 SEED CASE to one skill.

preview: no writes. pilot: create required skills + up to 10 case links.
full: create missing skills + one link for each of the 200 new seed cases.
Uses Salesforce CLI auth (sf.cmd on Windows), not HTTP tokens.
"""
import argparse
import json
import shutil
import subprocess
import sys
from collections import Counter

SKILLS = {
    'Technical': ['HESQA26 Mechanical Repair', 'HESQA26 Electrical Diagnostics',
                  'HESQA26 Electronics Troubleshooting', 'HESQA26 Preventive Maintenance',
                  'HESQA26 Equipment Installation'],
    'Billing': ['HESQA26 Invoice Investigation', 'HESQA26 Payment Reconciliation',
                'HESQA26 Contract Billing'],
}
PREFIX = 'HESQA26 SEED CASE %'


def sf(*args):
    exe = shutil.which('sf.cmd') or shutil.which('sf')
    if not exe:
        raise RuntimeError('Salesforce CLI not found (sf.cmd)')
    proc = subprocess.run([exe, *args, '--json'], capture_output=True, text=True)
    try:
        data = json.loads(proc.stdout)
    except ValueError:
        raise RuntimeError('Salesforce CLI did not return JSON: ' + (proc.stderr or proc.stdout)[:800])
    if proc.returncode or data.get('status', 0):
        raise RuntimeError(str(data.get('message') or data)[:1200])
    return data.get('result', data)


def query(org, soql):
    result = sf('data', 'query', '--target-org', org, '--query', soql)
    if result.get('done') is False:
        raise RuntimeError('SOQL query truncated; stopping safely')
    return result.get('records', [])


def create(org, obj, fields):
    # Salesforce CLI parses --values as a key=value expression. Quote values
    # containing spaces inside the argument (subprocess itself uses no shell).
    parts = []
    for key, value in fields.items():
        value = str(value)
        if any(ch in value for ch in ('\"', '\\', '\n', '\r')):
            raise RuntimeError(f'Unsupported character in CLI value for {key}')
        parts.append(f'{key}=\"{value}\"')
    values = ' '.join(parts)
    result = sf('data', 'create', 'record', '--target-org', org,
                '--sobject', obj, '--values', values)
    if not result.get('id'):
        raise RuntimeError(f'Create {obj} returned no ID: {result}')
    return result['id']


def verify_metadata(org):
    for obj, expected in [('Skill__c', {'Name'}),
                          ('Case_Skill__c', {'Case__c', 'Skill__c'})]:
        describe = sf('sobject', 'describe', '--sobject', obj, '--target-org', org)
        fields = {f['name']: f for f in describe['fields']}
        for field in expected:
            if not fields.get(field, {}).get('createable'):
                raise RuntimeError(f'{obj}.{field} not createable')
        mandatory = {f['name'] for f in describe['fields']
                     if f.get('createable') and not f.get('nillable')
                     and not f.get('defaultedOnCreate')}
        if not mandatory.issubset(expected):
            raise RuntimeError(f'Unexpected mandatory fields in {obj}: {mandatory - expected}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--org', default='project')
    parser.add_argument('--mode', choices=['preview', 'pilot', 'full'], default='preview')
    parser.add_argument('--pilot-limit', type=int, default=10)
    args = parser.parse_args()
    if args.pilot_limit < 1:
        parser.error('--pilot-limit must be positive')

    org_info = sf('org', 'display', '--target-org', args.org)
    if not org_info.get('id'):
        raise RuntimeError('Could not verify target org identity')
    print(f"Org={args.org} ({org_info['id']}); mode={args.mode}", flush=True)
    verify_metadata(args.org)

    cases = query(args.org, "SELECT Id, Subject, RecordType.DeveloperName "
                  "FROM Case WHERE Subject LIKE 'HESQA26 SEED CASE %' ORDER BY Subject")
    if not cases:
        raise RuntimeError('No HESQA26 SEED CASE records found; stopping')
    skills = query(args.org, 'SELECT Id, Name FROM Skill__c')
    links = query(args.org, 'SELECT Id, Case__c, Skill__c FROM Case_Skill__c')
    skill_ids = {s['Name']: s['Id'] for s in skills if s.get('Name')}
    existing_pairs = {(r['Case__c'], r['Skill__c']) for r in links}
    existing_by_case = {r['Case__c'] for r in links}
    selected_cases = []
    for case in cases:
        rt = (case.get('RecordType') or {}).get('DeveloperName')
        if rt not in SKILLS:
            raise RuntimeError(f"Unexpected record type {rt} for {case['Subject']}")
        if case['Id'] in existing_by_case:
            continue  # Preserve pre-existing Case Skill relationships, even if manually assigned.
        selected_cases.append(case)
    if args.mode == 'pilot':
        selected_cases = selected_cases[:args.pilot_limit]
    if args.mode == 'preview':
        print(f'Existing skills={len(skills)}; seed Cases={len(cases)}; '
              f'Cases with existing skill={len(cases)-len(selected_cases)}; '
              f'eligible={len(selected_cases)}')
        print('Will create missing skills from:')
        for group, names in SKILLS.items():
            print(f'  {group}: {", ".join(names)}')
        print('PREVIEW ONLY. Run --mode pilot to insert up to 10 links.')
        return

    # Only create skills required for the selected cases; full mode adds all eight.
    needed = {name for rt, names in SKILLS.items()
              if args.mode == 'full' or any((c.get('RecordType') or {}).get('DeveloperName') == rt
                                             for c in selected_cases)
              for name in names}
    created_skills = 0
    for name in sorted(needed):
        if name not in skill_ids:
            try:
                skill_ids[name] = create(args.org, 'Skill__c', {'Name': name})
                created_skills += 1
                print(f'Created Skill: {name}', flush=True)
            except Exception as exc:
                print(f'FAILED creating Skill {name}: {exc}', file=sys.stderr)
                raise

    created_links = 0
    failed = 0
    by_type = Counter()
    for case in selected_cases:
        rt = case['RecordType']['DeveloperName']
        # Stable deterministic selection; a rerun makes the same choice.
        names = SKILLS[rt]
        index = sum(ord(char) for char in case['Subject']) % len(names)
        skill_name = names[index]
        pair = (case['Id'], skill_ids[skill_name])
        if pair in existing_pairs:
            continue
        try:
            create(args.org, 'Case_Skill__c', {'Case__c': case['Id'],
                                             'Skill__c': skill_ids[skill_name]})
            created_links += 1
            by_type[rt] += 1
            print(f"Linked {created_links}/{len(selected_cases)}: {case['Subject']} -> {skill_name}", flush=True)
        except Exception as exc:
            failed += 1
            print(f"FAILED {case['Subject']}: {exc}", file=sys.stderr, flush=True)
            break  # Stop immediately; rerun is duplicate-safe.
    print(f'FINAL: skills created={created_skills}; Case Skills created={created_links}; '
          f'failed={failed}; breakdown={dict(by_type)}', flush=True)
    if failed:
        sys.exit(1)


if __name__ == '__main__':
    main()
