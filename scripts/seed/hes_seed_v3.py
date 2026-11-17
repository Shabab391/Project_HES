#!/usr/bin/env python3
"""HES scenario-based Salesforce seed loader. CLI-authenticated, preview-only by default.
No token extraction. A pilot or full load persists records and may fire automations.
"""
import argparse, csv, datetime as dt, json, random, shutil, subprocess, sys
from collections import Counter
from pathlib import Path
ROOT=Path(__file__).resolve().parent
PREFIX='HESQA26'
REGIONS=['Benelux','Nordics','DACH']

def sf(*args):
    exe=shutil.which('sf.cmd') or shutil.which('sf')
    if not exe: raise RuntimeError('Salesforce CLI missing from PATH')
    p=subprocess.run([exe,*args,'--json'],capture_output=True,text=True)
    try: data=json.loads(p.stdout)
    except ValueError: raise RuntimeError('Salesforce CLI did not return JSON: '+(p.stderr or p.stdout)[:600])
    if p.returncode or data.get('status',0): raise RuntimeError(data.get('message',str(data))[:700])
    return data.get('result',data)

class Org:
    def __init__(self,alias):
        self.alias=alias;self.cache={}
        info=sf('org','display','--target-org',alias)
        self.org_id=info.get('id');self.url=info.get('instanceUrl')
        if not self.org_id:raise RuntimeError('Org ID unavailable; stop before writes')
    def describe(self,obj):
        if obj not in self.cache:self.cache[obj]=sf('sobject','describe','--sobject',obj,'--target-org',self.alias)
        return self.cache[obj]
    def query(self,q):return sf('data','query','--query',q,'--target-org',self.alias).get('records',[])
    def create(self,obj,data):
        parts=[]
        for k,v in data.items():
            if isinstance(v,bool):val=str(v).lower()
            elif isinstance(v,(int,float)):val=str(v)
            else:
                val=str(v)
                if any(c in val for c in ('"','\\','\n','\r')):raise RuntimeError('Unsupported CLI quoting in '+k)
                val='"'+val+'"'
            parts.append(k+'='+val)
        return sf('data','create','record','--sobject',obj,'--values',' '.join(parts),'--target-org',self.alias).get('id')
    def fields(self,obj):return {x['name']:x for x in self.describe(obj)['fields']}
    def pick(self,obj,name):return [x['value'] for x in self.fields(obj).get(name,{}).get('picklistValues',[]) if x.get('active')]
    def choose(self,obj,name,wanted):
        choices=self.pick(obj,name)
        return next((x for x in wanted if x in choices),None)
    def recordtypes(self,obj):
        return {x.get('name'):x.get('recordTypeId') for x in self.describe(obj).get('recordTypeInfos',[]) if x.get('available') and x.get('recordTypeId')}
    def find(self,obj,field,value):
        v=str(value).replace('\\','\\\\').replace("'","\\'")
        r=self.query(f"SELECT Id FROM {obj} WHERE {field} = '{v}' LIMIT 1")
        return r[0]['Id'] if r else None

ALIASES={
 'Equipment':['Equipment__c'],'CoveragePlan':['Coverage_Plan__c','CoveragePlan__c'],
 'EquipmentCoverage':['Equipment_Coverage__c'], 'WorkSegment':['Work_Segment__c'],
 'CaseSkill':['Case_Skill__c'],'Capacity':['Capacity__c'], 'Skill':['Skill__c']}
FIELDS={
 'Account':['Region__c','Region'],
 'Equipment':['Customer__c','Account__c','Product__c','Product2__c','Serial_Number__c','Site_Location__c','Last_Service_Date__c'],
 'CoveragePlan':['Customer__c','Account__c','Status__c','Service_Level__c','Start_Date__c','End_Date__c'],
 'EquipmentCoverage':['Equipment__c','Coverage_Plan__c'],
 'Case':['Equipment__c','Estimated_Effort_Hours__c','Scheduling_Status__c','Needs_Replanning__c','Closure_Reason__c'],
 'Opportunity':['Discount_Percent__c']}

def discover(org):
    objs={};gaps=[];details={}
    for key,candidates in ALIASES.items():
        for name in candidates:
            try:org.describe(name);objs[key]=name;break
            except Exception:continue
        if key not in objs:gaps.append(f'Object {key}: not found under candidate API names')
    for key in ['Account','Contact','Product2','Opportunity','Case',*objs.values()]:
        try:
            fs=org.fields(key);details[key]={
                'required_on_create':[n for n,f in fs.items() if f.get('createable') and not f.get('nillable') and not f.get('defaultedOnCreate') and n!='OwnerId'],
                'fields':{n:{'exists':n in fs,'createable':fs.get(n,{}).get('createable',False),'type':fs.get(n,{}).get('type'), 'picklist':org.pick(key,n) if n in fs else []} for n in FIELDS.get(next((k for k,v in objs.items() if v==key),key),[])},
                'record_types':org.recordtypes(key),
                'status_values':org.pick(key,'Status') if key=='Case' else [],
                'stage_values':org.pick(key,'StageName') if key=='Opportunity' else []}
        except Exception as e:gaps.append(f'Describe {key}: {e}')
    return objs,details,gaps

def val(org,obj,payload):
    fs=org.fields(obj);out={};missing=[];invalid=[]
    for k,v in payload.items():
        if v is None:continue
        if k not in fs or not fs[k].get('createable'):
            invalid.append(f'{k} missing/not createable');continue
        if fs[k]['type'] in ('picklist','multipicklist'):
            opts=org.pick(obj,k)
            if opts and str(v) not in opts:invalid.append(f'{k} invalid value {v}');continue
        out[k]=v
    for k,f in fs.items():
        if f.get('createable') and not f.get('nillable') and not f.get('defaultedOnCreate') and k!='OwnerId' and k not in out:missing.append(k)
    return out,missing,invalid

def scenarios(today):
    # Scenario inventory is deliberately separate from record creation; each ID is traceable.
    cov=['active','expired','future','draft','premium','standard','boundary-start','boundary-end','no-plan','mismatch-account']
    lifecycle=['new','working','escalated','closed','reopen-candidate']
    effort=[2,3,4,6,8,11,20]
    cases=[]
    for i in range(250):
        cases.append({'id':f'CASE-{i+1:03d}','case_type':'Technical' if i%4 else 'Billing',
            'lifecycle':lifecycle[i%len(lifecycle)],'coverage':cov[i%len(cov)],
            'origin':'Web' if i%2==0 else 'Email','effort_hours':effort[i%len(effort)],
            'priority':['Low','Medium','High'][i%3],
            'capacity_test':'8h-exact' if i%20==0 else '3h-split' if i%20==1 else 'over-capacity' if i%20==2 else 'bulk-200' if i<200 else 'general',
            'region':REGIONS[i%3]})
    opp=[]
    for i in range(40):
        opp.append({'id':f'OPP-{i+1:03d}','scenario':['open','discount-approval','rejected-discount','closed-won','closed-lost'][i%5],
                    'discount_percent':20 if i%5 in (1,2) else 5,'region':REGIONS[i%3]})
    plans=[]
    for i in range(30):
        t=cov[i%len(cov)]
        if t=='expired':a,b=today-dt.timedelta(days=400),today-dt.timedelta(days=1)
        elif t=='future':a,b=today+dt.timedelta(days=5),today+dt.timedelta(days=370)
        elif t=='boundary-start':a,b=today,today+dt.timedelta(days=90)
        elif t=='boundary-end':a,b=today-dt.timedelta(days=90),today
        else:a,b=today-dt.timedelta(days=90),today+dt.timedelta(days=180)
        plans.append({'id':f'PLAN-{i+1:03d}','scenario':t,'start':a.isoformat(),'end':b.isoformat(),'region':REGIONS[i%3]})
    return {'cases':cases,'opportunities':opp,'coverage_plans':plans,
      'engineer_scenarios':['8h daily capacity','3h split across days','weekend skip','holiday skip','unplaceable workload','60-day scheduling horizon','replanning','200-case bulk'],
      'knowledge_target':10}

def run(org,objs,manifest,mode,limit,results,allow_risky):
    today=dt.date.today(); created={}; count=0
    def add(obj,key,payload,lookup='Name',risky=False):
        nonlocal count
        if risky and not allow_risky:
            results.append({'object':obj,'key':key,'status':'MANUAL_SCENARIO','reason':'Potential automation/approval transition; execute separately with expected outcomes'});return None
        if mode=='pilot' and count>=limit:
            results.append({'object':obj,'key':key,'status':'DEFERRED','reason':'Pilot limit reached'});return None
        data,missing,invalid=val(org,obj,payload)
        if missing or invalid:
            results.append({'object':obj,'key':key,'status':'BLOCKED','reason':'; '.join(['required: '+','.join(missing)] if missing else []) + ('; invalid: '+','.join(invalid) if invalid else '')});return None
        if mode=='preview':results.append({'object':obj,'key':key,'status':'PREVIEW','payload':data});return 'PREVIEW:'+key
        try:
            old=org.find(obj,lookup,key)
            if old:results.append({'object':obj,'key':key,'status':'EXISTING','id':old});return old
            rid=org.create(obj,data)
            results.append({'object':obj,'key':key,'status':'CREATED','id':rid});count+=1;return rid
        except Exception as e:results.append({'object':obj,'key':key,'status':'FAILED','reason':str(e)});return None
    acct=[]
    reg=next((f for f in ['Region__c','Region'] if f in org.fields('Account')),None)
    for i in range(25):
        name=f'{PREFIX} Customer {i+1:03d}'
        d={'Name':name,'Industry':'Manufacturing'}
        if reg:d[reg]=REGIONS[i%3]
        acct.append(add('Account',name,d))
    contacts=[]
    for i in range(60):
        key=f'{PREFIX} Contact {i+1:03d}'
        contacts.append(add('Contact',key,{'FirstName':'HES','LastName':key,'AccountId':acct[i%25], 'Email':f'hesqa26.contact{i+1:03d}@example.invalid'},'LastName') if acct[i%25] else None)
    products=[]
    for i in range(8):
        name=f'{PREFIX} Product {i+1:02d}'
        products.append(add('Product2',name,{'Name':name,'ProductCode':f'{PREFIX}-P{i+1:02d}','IsActive':True}))
    eqobj=objs.get('Equipment');eq=[]
    if eqobj:
        fs=org.fields(eqobj);cust=next((x for x in ('Customer__c','Account__c') if x in fs),None)
        prod=next((x for x in ('Product__c','Product2__c') if x in fs),None)
        serial='Serial_Number__c' if fs.get('Serial_Number__c',{}).get('createable') else None
        if not serial:
            raise RuntimeError('Equipment serial field is not writable; cannot safely deduplicate Equipment records')
        for i in range(120):
            key=f'{PREFIX}-EQ-{i+1:04d}'
            # Equipment.Name is an Auto Number in this org: Salesforce generates it.
            d={}
            if fs.get('Name',{}).get('createable') and not fs['Name'].get('autoNumber'):
                d['Name']=f'{PREFIX} Equipment {i+1:03d}'
            if serial:d[serial]=key
            if cust:d[cust]=acct[i%25]
            if prod:d[prod]=products[i%8]
            if 'Site_Location__c' in fs:d['Site_Location__c']=f'HES Site {i%25+1:02d}'
            if 'Last_Service_Date__c' in fs:d['Last_Service_Date__c']=(today-dt.timedelta(days=i%120)).isoformat()
            eq.append(add(eqobj,key,d,serial or 'Name') if acct[i%25] and products[i%8] else None)
    planobj=objs.get('CoveragePlan');plans=[]
    if planobj:
        fs=org.fields(planobj);customer=next((x for x in ('Customer__c','Account__c') if x in fs),None)
        for i,scenario in enumerate(manifest['coverage_plans']):
            key=f'{PREFIX} Plan {i+1:03d}';d={'Name':key}
            if customer:d[customer]=acct[i%25]
            for f,k in [('Start_Date__c','start'),('End_Date__c','end')]:
                if f in fs:d[f]=scenario[k]
            if 'Status__c' in fs:
                preferred=['Draft'] if scenario['scenario']=='draft' else ['Active','Approved','Draft']
                d['Status__c']=org.choose(planobj,'Status__c',preferred)
            if 'Service_Level__c' in fs:d['Service_Level__c']=org.choose(planobj,'Service_Level__c',['Premium'] if scenario['scenario']=='premium' else ['Standard'])
            plans.append(add(planobj,key,d) if acct[i%25] else None)
    # Junction rows are not inserted automatically: plan/account alignment and lookup uniqueness
    # must be checked before creating coverage associations.
    if objs.get('EquipmentCoverage'):
        results.append({'object':objs['EquipmentCoverage'],'key':'COVERAGE-JUNCTION','status':'MANUAL_SCENARIO','reason':'120 associations require account-consistent mapping and junction uniqueness preflight; not safe to infer'})
    stages=org.pick('Opportunity','StageName');safe=next((x for x in stages if not any(t in x.lower() for t in ['closed','won','lost','negotiation'])),None)
    for i,scenario in enumerate(manifest['opportunities']):
        name=f'{PREFIX} Opportunity {i+1:03d}'
        if not acct[i%25]:continue
        if scenario['scenario']!='open':
            results.append({'object':'Opportunity','key':name,'status':'MANUAL_SCENARIO','reason':scenario['scenario']+' requires controlled approval/Closed Won transition and side-effect assertions'});continue
        if not safe:
            results.append({'object':'Opportunity','key':name,'status':'BLOCKED','reason':'No safe open stage found'});continue
        add('Opportunity',name,{'Name':name,'AccountId':acct[i%25],'StageName':safe,'CloseDate':(today+dt.timedelta(days=20+i)).isoformat(),'Amount':5000+i*100})
    casefs=org.fields('Case');rtypes=org.recordtypes('Case')
    statuses=org.pick('Case','Status');origins=org.pick('Case','Origin');priorities=org.pick('Case','Priority')
    for i,scenario in enumerate(manifest['cases']):
        key=f'{PREFIX} Case {i+1:03d}'
        # Only New cases inserted. Status changes, coverage evaluation, and scheduling must be verified via flows.
        if scenario['lifecycle']!='new':
            results.append({'object':'Case','key':key,'status':'MANUAL_SCENARIO','reason':scenario['lifecycle']+' lifecycle transition requires controlled update and verification'});continue
        if not acct[i%25] or not contacts[i%25]:continue
        rt=rtypes.get(scenario['case_type'])
        if not rt:
            results.append({'object':'Case','key':key,'status':'BLOCKED','reason':'Missing accessible '+scenario['case_type']+' record type'});continue
        d={'Subject':key,'Description':f"HES acceptance scenario {scenario['id']}: {scenario['coverage']}; {scenario['capacity_test']}",
           'AccountId':acct[i%25],'ContactId':contacts[i%25],'RecordTypeId':rt}
        if 'New' in statuses:d['Status']='New'
        if scenario['origin'] in origins:d['Origin']=scenario['origin']
        if scenario['priority'] in priorities:d['Priority']=scenario['priority']
        if 'Estimated_Effort_Hours__c' in casefs:d['Estimated_Effort_Hours__c']=scenario['effort_hours']
        if 'Equipment__c' in casefs and eq:d['Equipment__c']=eq[i%25]
        add('Case',key,d,'Subject')
    for name in ['WorkSegment','CaseSkill','Capacity','Skill']:
        if name in objs:results.append({'object':objs[name],'key':'DEPENDENT-RECORDS','status':'MANUAL_SCENARIO','reason':'Requires verified engineer IDs, scheduling output, and valid lookup references'})
    results.append({'object':'Knowledge','key':'KNOWLEDGE-10','status':'MANUAL_SCENARIO','reason':'Knowledge language, record type and publishing permissions not verified'})

def main():
    a=argparse.ArgumentParser()
    a.add_argument('--org',required=True)
    a.add_argument('--mode',choices=['inspect','preview','pilot','full'],default='preview')
    a.add_argument('--confirm-org-id',help='Required for pilot/full; exact Salesforce 18-character Org ID')
    a.add_argument('--pilot-limit',type=int,default=12)
    a.add_argument('--allow-risky-transitions',action='store_true',help='Reserved for future verified scenario runners; no effect on manual scenarios')
    args=a.parse_args()
    org=Org(args.org);print('Org:',org.url,'Org ID:',org.org_id)
    if args.mode in ('pilot','full') and args.confirm_org_id!=org.org_id:
        a.error('Writes require --confirm-org-id '+org.org_id)
    objs,details,gaps=discover(org)
    report={'org_id':org.org_id,'org_url':org.url,'resolved_objects':objs,'metadata':details,'gaps':gaps}
    (ROOT/'hes_metadata_report.json').write_text(json.dumps(report,indent=2),encoding='utf-8')
    manifest=scenarios(dt.date.today())
    (ROOT/'hes_scenario_manifest.json').write_text(json.dumps(manifest,indent=2),encoding='utf-8')
    if args.mode=='inspect':print('Metadata inspection complete. Gaps:',len(gaps));return 0
    results=[];run(org,objs,manifest,args.mode,args.pilot_limit,results,args.allow_risky_transitions)
    (ROOT/'hes_seed_results.json').write_text(json.dumps(results,indent=2),encoding='utf-8')
    with (ROOT/'hes_seed_summary.csv').open('w',newline='',encoding='utf-8') as f:
        w=csv.DictWriter(f,['object','key','status','id','reason'],extrasaction='ignore');w.writeheader();w.writerows(results)
    print('Mode:',args.mode,'Counts:',dict(Counter(x['status'] for x in results)))
    print('Output:',ROOT)
    return 1 if any(x['status'] in ('BLOCKED','FAILED') for x in results) else 0
if __name__=='__main__':
    try:sys.exit(main())
    except Exception as e:print('ERROR:',e,file=sys.stderr);sys.exit(2)
