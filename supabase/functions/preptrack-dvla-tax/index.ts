const origin='https://preptrack-9if.pages.dev';
const headers={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store','Content-Type':'application/json','Vary':'Origin'};
const reply=(data,status=200)=>new Response(JSON.stringify(data),{status,headers});
const norm=x=>String(x??'').toUpperCase().replace(/[^A-Z0-9]/g,'');
const validDate=x=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x?x:null;
const statuses=['Taxed','Untaxed','SORN','Not Taxed for on Road Use'];
function mapTax(data,v,checkedAt){
 const registration=norm(v.registration),make=norm(v.make);
 if(norm(data.registrationNumber)!==registration||!make||norm(data.make)!==make||!statuses.includes(data.taxStatus))return null;
 const prior=v.dvla_tax_check;
 const last=prior?.source==='DVLA Vehicle Enquiry Service'&&norm(prior.registration)===registration&&Number.isFinite(Date.parse(prior.last_observed_taxed_at))&&Date.parse(prior.last_observed_taxed_at)<=Date.parse(checkedAt)?prior.last_observed_taxed_at:null;
 return {registration,source:'DVLA Vehicle Enquiry Service',tax_status:data.taxStatus,tax_due_date:validDate(data.taxDueDate),checked_at:checkedAt,last_observed_taxed_at:data.taxStatus==='Taxed'?checkedAt:last};
}
Deno.serve(async req=>{
 if(req.headers.get('origin')&&req.headers.get('origin')!==origin)return reply({error:'Origin not permitted'},403);
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return reply({error:'Method not allowed'},405);
 const token=req.headers.get('authorization');if(!token||!/^Bearer [^\s]+\.[^\s]+\.[^\s]+$/.test(token))return reply({error:'Sign in as an administrator'},401);
 try{
  const base=Deno.env.get('SUPABASE_URL'),pub=JSON.parse(Deno.env.get('SUPABASE_PUBLISHABLE_KEYS')||'{}').default||Deno.env.get('SUPABASE_ANON_KEY');
  if(!base||!pub)return reply({error:'Supabase configuration missing'},503);
  const auth={apikey:pub,Authorization:token,Accept:'application/json'};
  const user=await fetch(base+'/auth/v1/user',{headers:auth,redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!user.ok)return reply({error:'Sign in again'},401);
  const u=await user.json();if(!u.id)return reply({error:'Invalid account'},401);
  const staff=await fetch(base+'/rest/v1/staff?select=role&id=eq.'+encodeURIComponent(u.id),{headers:auth,redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!staff.ok)return reply({error:'Staff authorization failed'},403);
  const rows=await staff.json();if(rows.length!==1||rows[0].role!=='admin')return reply({error:'Administrator only'},403);
  const body=await req.json(),id=body.id,preview=id==null&&typeof body.registration==='string';
  if(!preview&&(typeof id!=='string'||!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(id)))return reply({error:'Invalid vehicle ID'},400);
  const key=(Deno.env.get('DVLA_VES_API_KEY')||Deno.env.get('DVLA_API_KEY')||Deno.env.get('DVLA_VEHICLE_ENQUIRY_API_KEY')||'').trim();
  if(!key)return reply({error:'DVLA Vehicle Enquiry key not configured. Add DVLA_VES_API_KEY in Supabase Edge Function Secrets.',code:'DVLA_KEY_MISSING'},503);
  let v;
  if(preview){v={registration:body.registration,make:typeof body.make==='string'?body.make.trim().slice(0,100):''};}
  else{
  const lookup=await fetch(base+'/rest/v1/vehicles?select=id,registration,make,sold,vehicle_status,archived_at,deleted_at,dvla_tax_check&id=eq.'+encodeURIComponent(id),{headers:auth,redirect:'error',signal:AbortSignal.timeout(8000)});
  if(!lookup.ok)return reply({error:'Vehicle lookup failed'},502);
  v=(await lookup.json())[0];if(!v||v.sold||v.vehicle_status==='Sold'||v.archived_at||v.deleted_at)return reply({error:'Active stock only'},404);

  }
  const reg=norm(v.registration);if(!/^[A-Z0-9]{2,8}$/.test(reg))return reply({error:'Registration requires review'},422);
  const up=await fetch('https://driver-vehicle-licensing.api.gov.uk/vehicle-enquiry/v1/vehicles',{method:'POST',headers:{'x-api-key':key,'Content-Type':'application/json',Accept:'application/json'},body:JSON.stringify({registrationNumber:reg}),redirect:'error',signal:AbortSignal.timeout(16000)});
  if(!up.ok){const msg={401:'DVLA API key not authorised',403:'DVLA access restricted; check API key',404:'DVLA has no vehicle record for this registration',429:'DVLA rate limit reached — do not retry automatically',503:'DVLA service unavailable'};return reply({error:msg[up.status]||'DVLA returned HTTP '+up.status,provider_status:up.status},[400,401,403,404,429,503].includes(up.status)?up.status:502);}
  const actual=await up.json();
  if(preview&&!norm(v.make)&&norm(actual.registrationNumber)===reg&&typeof actual.make==='string'&&actual.make.trim())v.make=actual.make;
  const data=mapTax(actual,v,new Date().toISOString());
  if(!data)return reply({error:'DVLA identity or tax data could not be verified; nothing saved'},409);
  return reply(preview?{...data,official_make:String(actual.make||'').slice(0,100)}:data);
 }catch(e){return reply({error:e instanceof SyntaxError?'Invalid response or request':'DVLA connection failed or timed out; existing record unchanged'},502);}
});