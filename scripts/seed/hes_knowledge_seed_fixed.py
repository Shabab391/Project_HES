"""Seed nine HES Knowledge drafts via Salesforce CLI. Preview by default."""
import argparse
import json
import re
import shutil
import subprocess
import sys

EXPECTED_ORG_ID = '00DgK00000cH52DUAS'
ARTICLES = [
 ('Chiller - Initial Troubleshooting Checklist', 'hes-chiller-initial-troubleshooting', 'Initial checks for chiller service cases.', 'Confirm equipment serial number, site location, and symptoms. Check controller alarms and operating status. Record temperatures and pressures without bypassing protective devices. Escalate electrical or refrigerant work to qualified personnel.'),
 ('Chiller - Preventive Maintenance Visit', 'hes-chiller-preventive-maintenance', 'Preparing and documenting routine chiller maintenance.', 'Confirm coverage and schedule with the customer. Inspect accessible components, clean approved filters and surfaces according to manufacturer guidance, and document measured performance. Record findings and recommended follow-up on the Case.'),
 ('Chiller - Low Cooling Performance', 'hes-chiller-low-cooling-performance', 'Diagnosing reduced cooling performance.', 'Capture inlet and outlet temperatures, setpoint, load, flow indications, and active alarms. Compare readings with equipment specifications. Refer suspected refrigerant, pump, or control faults to an authorized engineer.'),
 ('Chiller - Alarm and Shutdown Response', 'hes-chiller-alarm-shutdown', 'Handling a chiller alarm or unexpected shutdown.', 'Record the exact alarm code, timestamp, operating conditions, and serial number. Follow site safety procedures and the manufacturer manual. Do not repeatedly reset protective trips. Create or update a Technical Case for investigation.'),
 ('Compressor - Initial Troubleshooting Checklist', 'hes-compressor-initial-troubleshooting', 'Initial checks for compressor service cases.', 'Capture the model, serial number, alarm code, run hours, and operating symptoms. Inspect visible leaks or unusual noise from a safe distance. Check available controller readings. Do not defeat pressure or temperature protection.'),
 ('Compressor - Preventive Maintenance Visit', 'hes-compressor-preventive-maintenance', 'Planning routine compressor maintenance.', 'Verify service coverage and manufacturer maintenance intervals. Arrange safe isolation by authorized staff. Document filter, lubrication, cooling, and inspection results as applicable to the model. Log any follow-up action in the Case.'),
 ('Compressor - High Discharge Temperature', 'hes-compressor-high-discharge-temperature', 'Investigating high compressor discharge temperature.', 'Record temperature trends, load, ambient conditions, and controller warnings. Check approved cooling and ventilation indicators. Stop and escalate if safety limits are exceeded. Only qualified technicians should inspect pressurized or energized components.'),
 ('Equipment Coverage - Service Eligibility', 'hes-equipment-coverage-service-eligibility', 'Checking whether equipment has an active coverage plan.', 'Find the Equipment record by serial number and confirm the customer Account. Review linked Equipment Coverage and the Coverage Plan start date, end date, and service level. Record the coverage outcome on the Case before arranging service.'),
 ('Technical Case - Preparing a Service Visit', 'hes-technical-case-service-visit', 'Information required before scheduling an engineer.', 'Create a Technical Case with customer, equipment, symptoms, estimated effort, and required Case Skills (Chiller or Compressor). Confirm site access and customer contact details. The dispatcher reviews scheduling status and available engineer capacity.'),
]

def sf(*args):
    exe = (shutil.which('sf.cmd') or shutil.which('sf')) if sys.platform == 'win32' else (shutil.which('sf') or shutil.which('sf.cmd'))
    if not exe:
        raise RuntimeError('Salesforce CLI not found on PATH.')
    p = subprocess.run([exe, *args, '--json'], text=True, capture_output=True)
    try:
        data = json.loads(p.stdout)
    except ValueError:
        raise RuntimeError((p.stderr or p.stdout)[:1000])
    if p.returncode or data.get('status', 0):
        raise RuntimeError(str(data.get('message') or data.get('result') or p.stderr)[:1200])
    return data.get('result', data)

def values_arg(fields):
    """Salesforce CLI requires single-quoted values inside one --values argument."""
    parts = []
    for key, value in fields.items():
        value = str(value)
        if any(x in value for x in ("'", '"', '\\', '\n', '\r')):
            raise ValueError(f'Unsupported character in {key}')
        parts.append(f"{key}='{value}'")
    return ' '.join(parts)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--org', default='project')
    parser.add_argument('--mode', choices=['preview', 'pilot', 'full'], default='preview')
    args = parser.parse_args()
    org = sf('org', 'display', '--target-org', args.org)
    org_id = org.get('id') or org.get('orgId')
    if org_id != EXPECTED_ORG_ID:
        raise RuntimeError(f'Org guard failed: expected {EXPECTED_ORG_ID}, got {org_id}')
    rows = sf('data', 'query', '--target-org', args.org, '--query',
              'SELECT Id, Title, UrlName, PublishStatus FROM Knowledge__kav').get('records', [])
    existing = {r['UrlName'].lower(): r for r in rows if r.get('UrlName')}
    existing_titles = {r['Title'].lower() for r in rows if r.get('Title')}
    pending = [a for a in ARTICLES if a[1].lower() not in existing and a[0].lower() not in existing_titles]
    print(f'Org: {args.org} ({org_id}); existing article versions: {len(rows)}; missing: {len(pending)}')
    for title, _, _, _ in pending:
        print('  +', title)
    if args.mode == 'preview':
        print('PREVIEW ONLY. Use --mode pilot for one draft, or --mode full for all missing drafts.')
        return
    # Repair the previously created Chiller draft (summary-only) without duplicating it.
    pilot_slug = ARTICLES[0][1]
    pilot_row = existing.get(pilot_slug)
    if args.mode in ('pilot', 'full') and pilot_row and pilot_row['PublishStatus'] == 'Draft':
        body = '<p>' + ARTICLES[0][3] + '</p>'
        sf('data', 'update', 'record', '--target-org', args.org,
           '--sobject', 'Knowledge__kav', '--record-id', pilot_row['Id'],
           '--values', values_arg({'Article_Body__c': body}))
        print('UPDATED EXISTING DRAFT BODY', ARTICLES[0][0], pilot_row['Id'])
    if args.mode == 'pilot':
        print('Pilot complete. No additional articles created.')
        return
    created = 0
    for title, slug, summary, body in pending:
        fields = {
            'Title': title, 'UrlName': slug, 'Language': 'en_US',
            'Summary': summary,
            'Article_Body__c': '<p>' + body + '</p>',
            'IsVisibleInPkb': 'false',
        }
        result = sf('data', 'create', 'record', '--target-org', args.org,
                    '--sobject', 'Knowledge__kav', '--values', values_arg(fields))
        print('CREATED DRAFT', title, result.get('id'))
        created += 1
    print(f'Created {created} draft article(s). Publishing is NOT performed by this script.')

if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        print('ERROR:', exc, file=sys.stderr)
        sys.exit(1)
