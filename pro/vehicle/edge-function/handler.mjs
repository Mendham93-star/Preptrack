const readKey=(env,modern,legacy)=>{try{const k=JSON.parse(env(modern)||'{}').default;if(k)return k}catch{}return env(legacy)||''};
const normalize=v=>String(v??'').toUpperCase().replace(/[^A-Z0-9]/g,'');
const safe=(v,max=100)=>typeof v==='string'?v.trim().slice(0,max):'';
const day=v=>{if(typeof v!=='string')return null;const x=v.slice(0,10);return /^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x?x:null};
const modelEqual=(a,b)=>{const t=x=>String(x??'').toUpperCase().replace(/[^A-Z0-9]+/g,' ').trim(),x=t(a),y=t(b);return !!x&&!!y&&(normalize(x)===normalize(y)||x.startsWith(y+' ')||y.startsWith(x+' '))};
export function mapDvsa(car,expected){
 if(!car||normalize(car.registration)!==normalize(expected.registration)||normalize(car.make)!==normalize(expected.make)||!modelEqual(car.model,expected.model))return null;
 const history=(Array.isArray(car.motTests)?car.motTests:[]).filter(t=>t&&day(t.completedDate)).map(t=>{
  const unit=safe(t.odometerUnit).toUpperCase();const numeric=typeof t.odometerValue==='number'||typeof t.odometerValue==='string'&&/^\d+$/.test(t.odometerValue)?Number(t.odometerValue):null;
  const reading=safe(t.odometerResultType).toUpperCase();
  const miles=numeric!==null&&Number.isInteger(numeric)&&numeric>=0&&numeric<=2000000&&['MI','KM'].includes(unit)&&!['NO_ODOMETER','UNREADABLE'].includes(reading)?Math.round(unit==='KM'?numeric/1.609344:numeric):null;
  return {date:day(t.completedDate),sort:safe(t.completedDate,50),result:safe(t.testResult,30).toUpperCase(),expiry:day(t.expiryDate),miles,defects:(Array.isArray(t.defects)?t.defects:[]).filter(d=>d&&typeof d==='object').slice(0,50).map(d=>({type:safe(d.type,40),text:safe(d.text,500),dangerous:d.dangerous===true}))};
 }).sort((a,b)=>b.sort.localeCompare(a.sort)).slice(0,100);
 const passed=history.find(t=>t.result==='PASSED'&&t.expiry),mileage=history.find(t=>t.miles!==null), latest=history[0];
 return {registration:normalize(expected.registration),official_make:safe(car.make),official_model:safe(car.model),colour:safe(car.primaryColour),fuel:safe(car.fuelType),registration_date:day(car.registrationDate)||day(car.firstUsedDate)||day(car.manufactureDate),mot_expiry:passed?.expiry??null,mot_status:latest?.result||'NO MOT RECORDS',last_mot_mileage:mileage?.miles??null,last_mot_date:mileage?.date??null,mot_history:history.map(({sort,...t})=>t),source:'DVSA MOT History',recall_caveat:'MOT history does not establish whether a recall is outstanding. Verify recalls separately by VIN.'};
}
const uuid=/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i;
export function makeHandler({env,fetcher=fetch}){
 return async req=>{
  const origin=env('PREPTRACK_ORIGIN'),requestOrigin=req.headers.get('origin');
  const headers={'content-type':'application/json','cache-control':'no-store','vary':'Origin','access-control-allow-methods':'POST, OPTIONS','access-control-allow-headers':'authorization, apikey, content-type, x-client-info'};
  if(origin&&requestOrigin===origin)headers['access-control-allow-origin']=origin;
  const respond=(status,body)=>new Response(JSON.stringify(body),{status,headers});
  if(!origin||!/^https:\/\/[^/]+$/.test(origin))return respond(503,{error:'Origin not configured'});
  if(requestOrigin&&requestOrigin!==origin)return respond(403,{error:'Origin not permitted'});
  if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(req.method!=='POST')return respond(405,{error:'Method not allowed'});
  const token=req.headers.get('authorization');if(!token?.startsWith('Bearer '))return respond(401,{error:'Sign in required'});
  const base=(env('SUPABASE_URL')||'').replace(/\/$/,'');const pub=readKey(env,'SUPABASE_PUBLISHABLE_KEYS','SUPABASE_ANON_KEY'),service=readKey(env,'SUPABASE_SECRET_KEYS','SUPABASE_SERVICE_ROLE_KEY');
  if(!base||!pub||!service)return respond(503,{error:'Lookup configuration missing'});
  const auth={apikey:pub,authorization:token,accept:'application/json'},priv={apikey:service,...(service.startsWith('sb_secret_')?{}:{authorization:'Bearer '+service}),'content-type':'application/json',accept:'application/json'};
  const call=(path,options={})=>fetcher(base+path,{...options,signal:AbortSignal.timeout(20000),redirect:'error'});
  try{
   const userRes=await call('/auth/v1/user',{headers:auth});if(!userRes.ok)return respond(401,{error:'Sign in again'});const user=await userRes.json();
   if(!uuid.test(user.id))return respond(401,{error:'Invalid account'});
   const staffRes=await call('/rest/v1/pt_staff?select=role,active&id=eq.'+encodeURIComponent(user.id),{headers:auth});
   if(!staffRes.ok)return respond(403,{error:'Staff authorization failed'});
   const staff=await staffRes.json();if(staff.length!==1||staff[0].role!=='admin'||!staff[0].active)return respond(403,{error:'Administrator only'});
   let body;try{body=await req.json()}catch{return respond(400,{error:'Invalid JSON'})}
   if(!uuid.test(body?.id||''))return respond(400,{error:'Vehicle ID required'});
   // Service role only, database rechecks staff + active stock + throttle. Never accept a raw registration.
   const claim=await call('/rest/v1/rpc/pt_begin_vehicle_check',{method:'POST',headers:priv,body:JSON.stringify({p_vehicle_id:body.id,p_actor_id:user.id})});
   if(!claim.ok)return respond(502,{error:'Lookup authorization failed'});
   const v=await claim.json();if(v.status!==200)return respond([403,404,429].includes(v.status)?v.status:502,{error:v.error||'Lookup unavailable'});
   const plate=normalize(v.registration);if(!/^[A-Z0-9]{2,8}$/.test(plate))return respond(422,{error:'Registration needs review'});
   const upstream=await call('/rest/v1/rpc/preptrack_dvsa_lookup',{method:'POST',headers:priv,body:JSON.stringify({plate})});
   if(!upstream.ok)return respond(502,{error:'Government service unavailable'});
   const result=await upstream.json();if(result.status!==200)return respond([400,404,429,503].includes(result.status)?result.status:502,{error:result.error||'Government lookup failed'});
   const mapped=mapDvsa(result.vehicle,v);if(!mapped)return respond(409,{error:'Vehicle identity requires manual review. No record was changed.'});
   const saved=await call('/rest/v1/rpc/pt_save_vehicle_check',{method:'POST',headers:priv,body:JSON.stringify({p_vehicle_id:body.id,p_actor_id:user.id,p_expected_registration:v.registration,p_expected_make:v.make,p_expected_model:v.model,p_result:mapped})});
   if(!saved.ok)return respond(409,{error:'Vehicle changed or permissions expired. No result saved.'});
   const final=await saved.json();if(final?.status!==200)return respond(409,{error:'Vehicle changed or permissions expired. No result saved.'});
   return respond(200,{message:'DVSA lookup saved',...mapped});
  }catch{return respond(502,{error:'Government service or database request failed. Previous records preserved.'})}
 };
}
