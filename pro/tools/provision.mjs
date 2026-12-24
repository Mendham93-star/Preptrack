// Owner-run provisioning for an ALREADY CREATED, cost-approved, isolated project.
// Never creates a billable project, never writes to Seacroft, never prints/extracts secrets.
// Node 20+. Dry-run by default. No dependencies.
import {readFile,writeFile,mkdir,copyFile} from 'node:fs/promises';
import {dirname,resolve,join} from 'node:path';
import {fileURLToPath,pathToFileURL} from 'node:url';
const root=resolve(dirname(fileURLToPath(import.meta.url)),'..');
const blocked=new Set(['xckglhggkbhdcwkcqysy','nbtvfdoeaadiqjseyjaa']);
const fail=m=>{throw Error(m)};
export function validate(m){
 if(!m||!['dealer','billing'].includes(m.mode))fail('Mode must be dealer or billing');
 if(!/^[a-z0-9]{20}$/.test(m.projectRef||'')||blocked.has(m.projectRef))fail('Select a new isolated project; existing Seacroft and paused project are blocked');
 if(!/^[a-z0-9]{20}$/.test(m.organizationId||'')||m.organizationId==='zizxhjmgeziktkerypic')fail('Use the separately approved organisation, not Preacher');
 if(!/^[a-z][a-z0-9-]{2,60}$/.test(m.slug||''))fail('Invalid deployment slug');
 const url=new URL(m.origin||'');if(url.protocol!=='https:'||url.origin!==m.origin||url.username||url.password||url.hostname.endsWith('.invalid')||url.hostname==='localhost')fail('A real unique HTTPS origin is required');
 if(typeof m.name!=='string'||!m.name.trim()||m.name.length>120)fail('Enter a deployment name');
 if(m.mode==='dealer'&&!['Starter','Professional','Enterprise'].includes(m.plan))fail('Invalid plan');
 const tasks=String(m.defaultTasks||'Mechanical inspection\nMOT check\nValet\nFinal inspection').split('\n').map(x=>x.trim()).filter(Boolean);
 if(tasks.length<1||tasks.length>30||tasks.some(x=>x.length>120))fail('Enter 1–30 preparation tasks, ≤120 characters each');
 return {...m,defaultTasks:tasks.join('\n')};
}
export function assertFresh(project,rows,m){
 if(project.status!=='ACTIVE_HEALTHY'||project.organization_id!==m.organizationId||project.id!==m.projectRef)fail('Wrong or unavailable project');
 if(!Array.isArray(rows)||rows.length!==1||Number(rows[0].public_tables)!==0||Number(rows[0].auth_users)!==0||Number(rows[0].storage_buckets)!==0)fail('Project is not empty; refuse to modify existing data');
}
export function configText(m,publicKey){
 if(!/^sb_publishable_[A-Za-z0-9_-]+$/.test(publicKey||''))fail('A modern publishable key is required, never a secret/service-role key');
 return 'window.PREPTRACK_CONFIG = '+JSON.stringify({mode:m.mode,dealership:m.name,supabaseUrl:'https://'+m.projectRef+'.supabase.co',publishableKey:publicKey,timezone:'Europe/London',currency:'GBP'},null,2)+';\n';
}
export async function makePlan(manifest){
 const m=validate(manifest);
 const schemas=m.mode==='dealer'?['dealer-schema.sql','vehicle/dealer-vehicle-schema.sql','vehicle/dvsa-provider.sql']:['billing/billing-schema.sql'];
 return {m,schemas,steps:['Confirm organisation and empty project','Disable public signup and restrict redirects','Install schemas in one transaction','Configure workspace name and jobs','Verify required tables and privileges','Deploy the relevant Edge Function with delivery disabled / dealer origin restricted','Create configured static deployment folder (publishable key only)','Owner invites initial admin via Auth and enrols existing UUID','Configure approved provider credentials','Run real staging permissions and delivery tests before launch']};
}
const sqlLiteral=v=>"'"+String(v).replace(/'/g,"''")+"'";
async function main(){
 const args=process.argv.slice(2),file=args.find(a=>!a.startsWith('--')),apply=args.includes('--apply');
 if(!file)fail('Usage: node pro/tools/provision.mjs <manifest.json> [--apply]');
 const {m,schemas,steps}=await makePlan(JSON.parse(await readFile(file,'utf8')));
 console.log(JSON.stringify({mode:m.mode,projectRef:m.projectRef,organisation:m.organizationId,slug:m.slug,steps,schemas,apply},null,2));
 if(!apply){console.log('DRY RUN: nothing created, configured, or billed.');return;}
 if(process.env.PT_CONFIRM_PROJECT!==m.projectRef)fail('Explicit PT_CONFIRM_PROJECT must match this dedicated project');
 const token=process.env.SUPABASE_ACCESS_TOKEN,publicKey=process.env.PT_PUBLISHABLE_KEY;
 if(!token)fail('A scoped management access token is required; set via secure environment');
 const cfg=configText(m,publicKey);
 async function api(path,method='GET',body){const r=await fetch('https://api.supabase.com/v1'+path,{method,headers:{Authorization:'Bearer '+token,'content-type':'application/json'},...(body?{body:JSON.stringify(body)}:{}),signal:AbortSignal.timeout(60000),redirect:'error'});if(!r.ok)fail('Management API '+method+' failed ('+r.status+'); inspect dashboard, do not retry blindly');return r.status===204?null:r.json()}
 const base='/projects/'+m.projectRef;
 const attrs=await api(base);
 const preflight=await api(base+'/database/query','POST',{query:"select (select count(*) from information_schema.tables where table_schema='public') public_tables,(select count(*) from auth.users) auth_users,(select count(*) from storage.buckets) storage_buckets",read_only:true});
 assertFresh(attrs,preflight,m);
 await api(base+'/config/auth','PATCH',{disable_signup:true,site_url:m.origin,uri_allow_list:m.origin});
 // Transactional install: remove standalone transaction delimiters from our known SQL scripts only.
 const contents=await Promise.all(schemas.map(s=>readFile(join(root,s),'utf8')));
 const ddl=contents.map(s=>s.replace(/^begin;\s*$/gmi,'').replace(/^commit;\s*$/gmi,'')).join('\n');
 const settings=m.mode==='dealer'?"update public.pt_settings set dealer_name="+sqlLiteral(m.name)+",plan="+sqlLiteral(m.plan)+",default_tasks="+sqlLiteral(m.defaultTasks)+" where id=1;":"update public.pt_billing_settings set business_name="+sqlLiteral(m.name)+",ready_to_issue=false where id=1;";
 await api(base+'/database/query','POST',{query:'begin;\n'+ddl+'\n'+settings+'\ncommit;'});
 const verified=await api(base+'/database/query','POST',{query:"select count(*) filter(where c.relrowsecurity) as secured,count(*) as tables from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relkind='r' and c.relname like 'pt_%'",read_only:true});
 if(!verified?.length||Number(verified[0].secured)!==Number(verified[0].tables)||Number(verified[0].tables)<(m.mode==='dealer'?13:6))fail('RLS/table verification failed; do not deploy');
 // Set the non-secret origin or the hard disabled billing flag. No provider credentials.
 await api(base+'/secrets','POST',m.mode==='dealer'?[{name:'PREPTRACK_ORIGIN',value:m.origin}]:[{name:'BILLING_DELIVERY_MODE',value:'disabled'}]);
 const folder=m.mode==='dealer'?'vehicle/edge-function':'billing/edge-function';
 const functionSlug=m.mode==='dealer'?'preptrack-pro-dvsa':'preptrack-billing';
 const form=new FormData();
 form.append('metadata',JSON.stringify({entrypoint_path:'index.ts',name:functionSlug,verify_jwt:m.mode==='dealer'}));
 for(const filename of ['index.ts','handler.mjs'])form.append('file',new Blob([await readFile(join(root,folder,filename),'utf8')],{type:'text/plain'}),filename);
 const deployed=await fetch('https://api.supabase.com/v1'+base+'/functions/deploy?slug='+functionSlug,{method:'POST',headers:{Authorization:'Bearer '+token},body:form,signal:AbortSignal.timeout(60000),redirect:'error'});
 if(!deployed.ok)fail('Function deployment failed ('+deployed.status+'); database may already be installed. Do not rerun full bootstrap.');
 const out=resolve(process.env.PT_OUTPUT_DIR||'./preptrack-deployments',m.slug);
 await mkdir(out,{recursive:true});
 for(const name of ['index.html','style.css','app.js','qr.js','QR-LICENSE.txt'])await copyFile(join(root,name),join(out,name));
 await writeFile(join(out,'config.js'),cfg,{flag:'wx'});
 console.log('Schema installed and RLS flags verified. Configured static build created at '+out+'. Do not publish until staging acceptance tests pass.');
 console.log('Remaining gated steps: Auth admin enrollment, provider credentials, and actual integration tests.');
}
if(process.argv[1]&&import.meta.url===pathToFileURL(resolve(process.argv[1])).href)main().catch(e=>{console.error(e.message);process.exitCode=1});
