#!/usr/bin/env python3
"""HES Equipment Coverage seed. Salesforce CLI auth only; preview is default.

Requires existing HESQA26 Equipment and Coverage Plans. Links only same-customer
records; one link per equipment; skips any equipment already linked to a plan.
"""
import argparse
import json
import shutil
import subprocess
import sys
from collections import Counter, defaultdict
from pathlib import Path

PREFIX = 'HESQA26'
OBJECT = 'Equipment_Coverage__c'


def sf(*args):
    exe = shutil.which('sf.cmd') or shutil.which('sf')
    if not exe:
        raise RuntimeError('Salesforce CLI (sf.cmd) not found in PATH')
    p = subprocess.run([exe, *args, '--json'], capture_output=True, text=True)
    try:
        result = json.loads(p.stdout)
    except ValueError:
        raise RuntimeError('Salesforce CLI did not return JSON: ' + (p.stderr or p.stdout)[:700])
    if p.returncode or result.get('status', 0):
        raise RuntimeError(str(result.get('message') or result)[:1000])
    return result.get('result', result)


def query(org, soql):
    result = sf('data', 'query', '--target-org', org, '--query', soql)
    records = list(result.get('records', []))
    if result.get('done') is False:
        raise RuntimeError('Query results were truncated; refusing to seed')
    return records


def create(org, equipment_id, plan_id):
    values = f'Equipment__c={equipment_id} Coverage_Plan__c={plan_id}'
    return sf('data', 'create', 'record', '--target-org', org,
              '--sobject', OBJECT, '--values', values).get('id')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--org', default='project')
    parser.add_argument('--mode', choices=['preview', 'pilot', 'full'], default='preview')
    parser.add_argument('--pilot-limit', type=int, default=10)
    args = parser.parse_args()
    if args.pilot_limit < 1:
        parser.error('--pilot-limit must be positive')

    orginfo = sf('org', 'display', '--target-org', args.org)
    org_id = orginfo.get('id')
    if not org_id:
        raise RuntimeError('Cannot verify org identity')
    print(f'Org={args.org}; Org ID={org_id}; mode={args.mode}', flush=True)

    describe = sf('sobject', 'describe', '--sobject', OBJECT, '--target-org', args.org)
    fields = {f['name']: f for f in describe['fields']}
    for name in ('Equipment__c', 'Coverage_Plan__c'):
        if not fields.get(name, {}).get('createable'):
            raise RuntimeError(f'{name} is missing or not createable')
    required = [name for name, f in fields.items() if f.get('createable')
                and not f.get('nillable') and not f.get('defaultedOnCreate')]
    if set(required) != {'Equipment__c', 'Coverage_Plan__c'}:
        raise RuntimeError(f'Unexpected required fields: {required}')

    equipment = query(args.org, "SELECT Id, Serial_Number__c, Customer__c FROM Equipment__c "
                      "WHERE Serial_Number__c LIKE 'HESQA26-EQ-%' ORDER BY Serial_Number__c")
    plans = query(args.org, "SELECT Id, Name, Customer__c, Start_Date__c, End_Date__c "
                  "FROM Coverage_Plan__c WHERE Name LIKE 'HESQA26 Plan %' ORDER BY Name")
    existing = query(args.org, 'SELECT Id, Equipment__c, Coverage_Plan__c FROM Equipment_Coverage__c')

    by_account = defaultdict(list)
    for plan in plans:
        if plan.get('Customer__c'):
            by_account[plan['Customer__c']].append(plan)
    for p in by_account.values():
        p.sort(key=lambda x: x['Name'])

    existing_equipment = {row['Equipment__c'] for row in existing if row.get('Equipment__c')}
    candidates, blocked = [], []
    account_rotation = Counter()
    for eq in equipment:
        if eq['Id'] in existing_equipment:
            continue  # do not change existing coverage or add duplicate links
        account = eq.get('Customer__c')
        options = by_account.get(account, [])
        if not account or not options:
            blocked.append(eq.get('Serial_Number__c', eq['Id']))
            continue
        plan = options[account_rotation[account] % len(options)]
        account_rotation[account] += 1
        candidates.append({'equipment_id': eq['Id'], 'equipment_serial': eq['Serial_Number__c'],
                           'account_id': account, 'plan_id': plan['Id'],
                           'plan_name': plan['Name'], 'start': plan.get('Start_Date__c'),
                           'end': plan.get('End_Date__c')})

    print(f'Seed Equipment={len(equipment)}; Seed Plans={len(plans)}; '
          f'Existing junctions (all)={len(existing)}; '
          f'Seed Equipment already linked={len(equipment)-len(candidates)-len(blocked)}; '
          f'Eligible to insert={len(candidates)}; No matching plan={len(blocked)}', flush=True)
    if not equipment or not plans:
        raise RuntimeError('Expected seed Equipment and Coverage Plans were not found; no writes made')
    if blocked:
        print('WARNING: Equipment without same-account plan:', ', '.join(blocked[:12]), flush=True)
    if args.mode == 'pilot':
        selected = candidates[:args.pilot_limit]
    elif args.mode == 'full':
        selected = candidates
    else:
        selected = candidates[:10]

    if args.mode == 'preview':
        print('PREVIEW ONLY. First 10 planned relationships:', flush=True)
        for row in selected:
            print(f"  {row['equipment_serial']} -> {row['plan_name']} ({row['start']} to {row['end']})")
        print('Run --mode pilot for first 10 writes; --mode full after verification.')
        return 0

    results = []
    for i, row in enumerate(selected, 1):
        try:
            rid = create(args.org, row['equipment_id'], row['plan_id'])
            if not rid:
                raise RuntimeError('Salesforce returned no created record ID')
            results.append({**row, 'status': 'CREATED', 'id': rid})
            print(f'[{i}/{len(selected)}] CREATED {row["equipment_serial"]} -> {row["plan_name"]}', flush=True)
        except Exception as exc:
            results.append({**row, 'status': 'FAILED', 'error': str(exc)})
            print(f'FAILED: {row["equipment_serial"]}: {exc}', file=sys.stderr, flush=True)
            print('Stopping on first failure; rerun safely after fixing the issue.', file=sys.stderr)
            break

    out = Path(__file__).with_name('hes_equipment_coverage_seed_results.json')
    out.write_text(json.dumps({'org_id': org_id, 'mode': args.mode,
                               'results': results, 'blocked': blocked}, indent=2), encoding='utf-8')
    counts = Counter(r['status'] for r in results)
    print(f'FINAL: inserted={counts["CREATED"]}; failed={counts["FAILED"]}; results={out.name}', flush=True)
    return 1 if counts['FAILED'] or blocked else 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except Exception as e:
        print(f'ERROR: {e}', file=sys.stderr)
        sys.exit(2)
