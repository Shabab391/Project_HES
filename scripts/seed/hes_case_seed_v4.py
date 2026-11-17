"""HES Case seed v4 — pilot 10, then total 200 new Cases.

Run from VS Code PowerShell:
  python hes_case_seed_v4.py --mode pilot
  python hes_case_seed_v4.py --mode full

Uses Salesforce CLI authentication for all operations. Alias 'project' (override with --org). Does not change
validation rules, flows, assignment rules, or existing Cases.
"""
import argparse
import json
import shutil
import subprocess
import sys

PREFIX = 'HESQA26 SEED CASE '


def sf_json(args):
    exe = shutil.which('sf.cmd') or shutil.which('sf')
    if not exe:
        raise RuntimeError('Salesforce CLI not found in PATH')
    result = subprocess.run([exe, *args, '--json'], capture_output=True, text=True)
    try:
        payload = json.loads(result.stdout)
    except json.JSONDecodeError:
        raise RuntimeError(f'CLI returned invalid JSON: {result.stderr[:500]} {result.stdout[:500]}')
    if result.returncode or payload.get('status', 0):
        raise RuntimeError(f"Salesforce CLI: {payload.get('message') or result.stderr or payload}")
    return payload.get('result', payload)


class SF:
    """Use Salesforce CLI's existing authentication for ALL operations."""
    def __init__(self, org):
        self.org = org
        info = sf_json(['org', 'display', '--target-org', org])
        self.org_id = info.get('id')
        if not self.org_id:
            raise RuntimeError('Salesforce org ID missing; refusing to write')
        print(f"Connected to {info.get('instanceUrl')} (Org ID: {self.org_id})")

    def describe(self, obj):
        return sf_json(['sobject', 'describe', '--sobject', obj, '--target-org', self.org])

    def query(self, soql):
        return sf_json(['data', 'query', '--query', soql, '--target-org', self.org]).get('records', [])

    def create(self, obj, record):
        parts = []
        for key, value in record.items():
            if key == 'attributes':
                continue
            if isinstance(value, bool):
                formatted = str(value).lower()
            elif isinstance(value, (int, float)):
                formatted = str(value)
            else:
                value = str(value)
                if any(ch in value for ch in ('"', '\\', '\n', '\r')):
                    raise ValueError(f'Unsupported CLI quoting in {key}')
                formatted = '"' + value + '"'
            parts.append(f'{key}={formatted}')
        return sf_json(['data', 'create', 'record', '--sobject', obj,
                        '--values', ' '.join(parts), '--target-org', self.org])

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--mode', choices=['pilot', 'full'], required=True)
    parser.add_argument('--org', default='project')
    args = parser.parse_args()
    sf = SF(args.org)
    target = 10 if args.mode == 'pilot' else 200

    # Confirm writable fields and org-specific picklist options before DML.
    fields = {f['name']: f for f in sf.describe('Case')['fields']}
    required = ['Subject', 'Status', 'Origin', 'Priority', 'RecordTypeId',
                'AccountId', 'ContactId', 'Equipment__c', 'Estimated_Effort_Hours__c',
                'Scheduling_Status__c', 'Description']
    missing = [name for name in required if name not in fields or not fields[name]['createable']]
    if missing:
        sys.exit('STOP: Required Case fields not createable: ' + ', '.join(missing))

    def allowed(name, candidate):
        opts = {x['value'] for x in fields[name].get('picklistValues', []) if x['active']}
        if opts and candidate not in opts:
            raise RuntimeError(f'{name} does not allow {candidate!r}; allowed: {sorted(opts)}')
        return candidate

    types = sf.query("SELECT Id, DeveloperName FROM RecordType WHERE SObjectType = 'Case' AND IsActive = true")
    type_ids = {r['DeveloperName'].lower(): r['Id'] for r in types}
    for key in ('technical', 'billing'):
        if key not in type_ids:
            sys.exit(f'STOP: Case Record Type {key} missing; found {list(type_ids)}')

    accounts = sf.query("SELECT Id, Name FROM Account WHERE Name LIKE 'HESQA26 Customer %' ORDER BY Name")
    contacts = sf.query("SELECT Id, AccountId FROM Contact WHERE AccountId != null ORDER BY CreatedDate")
    equipment = sf.query("SELECT Id, Customer__c FROM Equipment__c WHERE Customer__c != null ORDER BY CreatedDate")
    if not accounts or not contacts or not equipment:
        sys.exit(f'STOP: insufficient linked seed records (Accounts={len(accounts)}, Contacts={len(contacts)}, Equipment={len(equipment)}).')

    account_ids = {a['Id'] for a in accounts}
    contacts_by_account = {}
    for c in contacts:
        if c['AccountId'] in account_ids:
            contacts_by_account.setdefault(c['AccountId'], []).append(c['Id'])
    equipment_by_account = {}
    for e in equipment:
        if e['Customer__c'] in account_ids:
            equipment_by_account.setdefault(e['Customer__c'], []).append(e['Id'])
    eligible = [a for a in accounts if a['Id'] in contacts_by_account and a['Id'] in equipment_by_account]
    if not eligible:
        sys.exit('STOP: no HESQA26 Account has both Contact and Equipment. No Cases inserted.')

    existing = sf.query(f"SELECT Id, Subject FROM Case WHERE Subject LIKE '{PREFIX}%' ")
    existing_subjects = {r['Subject'] for r in existing}
    subjects = [f'{PREFIX}{i:03d}' for i in range(1, target + 1)]
    pending = [(i, s) for i, s in enumerate(subjects, 1) if s not in existing_subjects]
    print(f'Mode={args.mode}; target={target}; already present={target-len(pending)}; to insert={len(pending)}')
    print(f'Eligible linked Accounts={len(eligible)}; org={args.org}')
    if not pending:
        print('Nothing to insert. Idempotency check passed.')
        return

    # No Closed status or Scheduled status: those may invoke closure validation
    # or planner/capacity flows. This intentionally seeds safe case intake states.
    scenarios = [
        ('Technical', 'New', 'High', 'Web', 'Equipment overheating during operation'),
        ('Technical', 'Working', 'Medium', 'Phone', 'Intermittent equipment fault requiring diagnosis'),
        ('Technical', 'Escalated', 'High', 'Email', 'Recurring hardware failure after initial inspection'),
        ('Technical', 'New', 'Low', 'Email', 'Preventive service and calibration request'),
        ('Billing', 'New', 'Medium', 'Web', 'Invoice discrepancy for equipment maintenance'),
        ('Billing', 'Working', 'High', 'Phone', 'Urgent service contract billing clarification'),
        ('Billing', 'Escalated', 'Medium', 'Email', 'Disputed service charge awaiting review'),
        ('Technical', 'Working', 'Medium', 'Web', 'Equipment diagnostic alert and performance degradation'),
        ('Technical', 'New', 'High', 'Phone', 'Equipment not starting at customer site'),
        ('Billing', 'New', 'Low', 'Email', 'Request for coverage invoice explanation'),
    ]
    records = []
    for i, subject in pending:
        acc = eligible[(i - 1) % len(eligible)]
        acc_id = acc['Id']
        kind, status, priority, origin, issue = scenarios[(i - 1) % len(scenarios)]
        contact_ids = contacts_by_account[acc_id]
        equipment_ids = equipment_by_account[acc_id]
        records.append({
            'attributes': {'type': 'Case'},
            'Subject': subject,
            'Description': f'HES analytics seed case #{i:03d}. {issue}. Customer: {acc["Name"]}. Synthetic testing data.',
            'RecordTypeId': type_ids[kind.lower()],
            'AccountId': acc_id,
            'ContactId': contact_ids[((i - 1) // len(eligible)) % len(contact_ids)],
            'Equipment__c': equipment_ids[((i - 1) // len(eligible)) % len(equipment_ids)],
            'Status': allowed('Status', status),
            'Priority': allowed('Priority', priority),
            'Origin': allowed('Origin', origin),
            'Scheduling_Status__c': allowed('Scheduling_Status__c', 'Unscheduled'),
            'Estimated_Effort_Hours__c': [2, 3, 4, 6, 8, 11, 20][(i - 1) % 7],
        })

    success, failures = 0, []
    for index, record in enumerate(records, 1):
        try:
            result = sf.create('Case', record)
            if not result.get('id'):
                raise RuntimeError(f'Create returned no ID: {result}')
            success += 1
        except Exception as exc:
            failures.append((record['Subject'], str(exc)))
            print(f'FAILED: {record["Subject"]}: {exc}')
            print('Stopping on first error; rerun is idempotent.')
            break
        if index % 10 == 0 or index == len(records):
            print(f'Processed {index}/{len(records)}; inserted={success}; failed={len(failures)}')

    print(f'FINAL: inserted={success}; failed={len(failures)}')
    for subject, errors in failures[:10]:
        print(subject, json.dumps(errors))
    if failures:
        sys.exit(1)
    print('Next: verify Salesforce counts before proceeding.')


if __name__ == '__main__':
    main()
