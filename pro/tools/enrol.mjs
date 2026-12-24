// Enrol an already existing, confirmed Auth account; does not send email.
import {readFile} from 'node:fs/promises';
import {validate} from './provision.mjs';
const args=process.argv.slice(2),file=args[0],uid=args[1],name=args[2],role=args[3]||'admin',apply=args.includes('--apply');
try{
 const m=validate(JSON.parse(await readFile(file,'utf8')));
 if(!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(uid)||!name?.trim()||name.length>120||!['admin','staff'].includes(role)||m.mode==='billing'&&role!=='admin')throw Error('Require manifest, confirmed Auth UUID, display name, and valid role');
 console.log('Enrol existing Auth account as '+role+' in '+m.slug+'; no email is sent.');
 if(!apply){console.log('DRY RUN: no membership created.');process.exit(0)}
 const token=process.env.SUPABASE_ACCESS_TOKEN;
 if(!token||process.env.PT_CONFIRM_PROJECT!==m.projectRef)throw Error('Set scoped token and matching explicit project confirmation');
 const base='https://api.supabase.com/v1/projects/'+m.projectRef;
 const headers={Authorization:'Bearer '+token,'content-type':'application/json'};
 async function query(query,parameters=[],read_only=false){const r=await fetch(base+'/database/query',{method:'POST',headers,body:JSON.stringify({query,parameters,read_only}),signal:AbortSignal.timeout(30000),redirect:'error'});if(!r.ok)throw Error('Membership operation failed: '+r.status);return r.json()}
 const p=await fetch(base,{headers,signal:AbortSignal.timeout(15000),redirect:'error'});if(!p.ok)throw Error('Project verification failed');
 const pr=await p.json();if(pr.id!==m.projectRef||pr.organization_id!==m.organizationId||pr.status!=='ACTIVE_HEALTHY')throw Error('Wrong or unavailable project');
 const account=await query("select id, email_confirmed_at is not null as confirmed from auth.users where id=$1::uuid",[uid],true);
 if(account.length!==1||!account[0].confirmed)throw Error('Auth account not confirmed or absent');
 const existing=await query("select role,active from public.pt_staff where id=$1::uuid",[uid],true);
 if(existing.length){if(existing[0].role===role&&existing[0].active){console.log('Already enrolled, no change');process.exit(0)}throw Error('Existing membership differs; no automatic elevation/reactivation')}
 const result=await query("insert into public.pt_staff(id,name,role,active) values($1::uuid,$2,$3,true) returning role,active",[uid,name,role]);
 if(result?.length!==1||result[0].role!==role||!result[0].active)throw Error('Enrollment could not be verified');
 console.log('Confirmed account enrolled and verified.');
}catch(e){console.error(e.message);process.exitCode=1}
