const origin='https://preptrack-9if.pages.dev';
const headers={'Access-Control-Allow-Origin':origin,'Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store','Content-Type':'application/json','Vary':'Origin'};
const reply=(data:unknown,status=200)=>new Response(JSON.stringify(data),{status,headers});
const norm=(x:unknown)=>String(x??'').toUpperCase().replace(/[^A-Z0-9]/g,'');
const date=(x:unknown)=>typeof x==='string'&&/^\d{4}-\d{2}-\d{2}$/.test(x)&&Number.isFinite(Date.parse(x))&&new Date(x).toISOString().slice(0,10)===x?x:null;
const dvsaSource='DVSA MOT History';
const safeText=(v:unknown,n=100)=>typeof v==='string'?v.trim().slice(0,n):'';
const dvsaDate=(v:unknown)=>typeof v==='string'?date(v.slice(0,10)):null;
const modelMatches=(a:unknown,b:unknown)=>{
 const tokenize=(v:unknown)=>String(v??'').toUpperCase().replace(/[^A-Z0-9]+/g,' ').trim();
 const x=tokenize(a),y=tokenize(b);
 return !!x&&!!y&&(norm(x)===norm(y)||x.startsWith(y+' ')||y.startsWith(x+' '));
};
function mapDvsa(car:any,reg:string){
 const actualReg=norm(car.registration),make=safeText(car.make),model=safeText(car.model);
 if(actualReg!==reg||!make||!model)return null;
 const history=(Array.isArray(car.motTests)?car.motTests:[]).filter((t:any)=>t&&typeof t==='object'&&dvsaDate(t.completedDate)).map((t:any)=>{
   const unit=String(t.odometerUnit??'').toUpperCase();
   const value=typeof t.odometerValue==='number'||(typeof t.odometerValue==='string'&&/^\d+$/.test(t.odometerValue))?Number(t.odometerValue):null;
   const reading=String(t.odometerResultType??'').toUpperCase();
   const miles=value!==null&&Number.isInteger(value)&&value>=0&&value<=2000000&&['MI','KM'].includes(unit)&&!['NO_ODOMETER','UNREADABLE'].includes(reading)?Math.round(unit==='KM'?value/1.609344:value):null;
   const defects=(Array.isArray(t.defects)?t.defects:[]).filter((d:any)=>d&&typeof d==='object').slice(0,50).map((d:any)=>({type:safeText(d.type,40),text:safeText(d.text,500),dangerous:d.dangerous===true})).filter((d:any)=>d.type||d.text);
   return {date:dvsaDate(t.completedDate),sort_date:String(t.completedDate),result:safeText(t.testResult,30).toUpperCase(),expiry:date(t.expiryDate),miles,odometer_value:miles!==null?value:null,odometer_unit:miles!==null?unit:null,defects};
 }).sort((a:any,b:any)=>b.sort_date.localeCompare(a.sort_date)).slice(0,100);
 const latest=history[0],passed=history.find((t:any)=>t.result==='PASSED'&&t.expiry),latestMileage=history.find((t:any)=>t.miles!==null);
 const registered=date(car.registrationDate)??date(car.firstUsedDate)??date(car.manufactureDate);
 return {registration:reg,make,model,year:registered?Number(registered.slice(0,4)):null,registration_date:registered,colour:safeText(car.primaryColour),fuel:safeText(car.fuelType),source:dvsaSource,checked_at:new Date().toISOString(),mot_expiry:passed?.expiry??null,mot_status:latest?.result||'NO MOT RECORDS',last_mot_mileage:latestMileage?.miles??null,last_mot_date:latestMileage?.date??null,mot_history:history.map(({sort_date,...item}:any)=>item),possible_recalls:null,recall_notices:[],recall_caveat:'DVSA MOT history does not provide outstanding recall status.'};
}
Deno.serve(async(req)=>{
 if(req.headers.get('origin')&&req.headers.get('origin')!==origin)return reply({error:'Origin not permitted'},403);
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return reply({error:'Method not allowed'},405);
 const token=req.headers.get('authorization');if(!token||!/^Bearer [^\s]+\.[^\s]+\.[^\s]+$/.test(token))return reply({error:'Sign in as an administrator'},401);
 let stage='Sign-in verification';
 try{
 const base=Deno.env.get('SUPABASE_URL');
 const pub=JSON.parse(Deno.env.get('SUPABASE_PUBLISHABLE_KEYS')||'{}').default||Deno.env.get('SUPABASE_ANON_KEY');
 if(!base||!pub)return reply({error:'Supabase client configuration missing'},503);
 const auth={apikey:pub,Authorization:token,Accept:'application/json'};
 const user=await fetch(base+'/auth/v1/user',{headers:auth,redirect:'error'});if(!user.ok)return reply({error:'Sign in again'},401);
 const u=await user.json();if(!u.id)return reply({error:'Invalid account'},401);
 stage='Staff permissions';
 const staff=await fetch(base+'/rest/v1/staff?select=role&id=eq.'+encodeURIComponent(u.id),{headers:auth,redirect:'error'});if(!staff.ok)return reply({error:'Staff authorization failed'},403);
 const rows=await staff.json();if(rows.length!==1||rows[0].role!=='admin')return reply({error:'Administrator only'},403);
 const body=await req.json();const id=body.id;
 const lookup=id==null && typeof body.registration==='string';
 let v:any;
 if(lookup){v={registration:body.registration};}else{
 if(typeof id!=='string'||!/^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/i.test(id))return reply({error:'Invalid vehicle ID'},400);
 stage='Active stock lookup';
 const vr=await fetch(base+'/rest/v1/vehicles?select=id,registration,make,model,sold,vehicle_status,deleted_at,archived_at,vehicle_api_check&id=eq.'+encodeURIComponent(id),{headers:auth,redirect:'error'});
 if(!vr.ok)return reply({error:'Stock lookup failed'},502);
 const list=await vr.json();v=list[0];if(!v||v.sold||v.vehicle_status==='Sold'||v.deleted_at||v.archived_at)return reply({error:'Active stock only'},404);}
 const reg=norm(v.registration);if(!/^[A-Z0-9]{2,8}$/.test(reg))return reply({error:'Registration needs review'},422);
 stage='DVSA MOT History connection';
 const serviceKey=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
 let dvsaFailure:any={status:503,error:'DVSA server configuration missing'};
 if(serviceKey){
  try{
   const upstream=await fetch(base+'/rest/v1/rpc/preptrack_dvsa_lookup',{method:'POST',headers:{apikey:serviceKey,Authorization:'Bearer '+serviceKey,'Content-Type':'application/json',Accept:'application/json'},body:JSON.stringify({plate:reg}),signal:AbortSignal.timeout(16000),redirect:'error'});
   if(upstream.ok){
    const official=await upstream.json();
    if(official.status===200&&official.vehicle){
     const data=mapDvsa(official.vehicle,reg);
     if(!data)return reply({error:'DVSA vehicle identity requires review'},409);
     const old=v.vehicle_api_check;
     const verifiedAlias=!lookup&&old?.source===dvsaSource&&typeof old.identity_match==='string'&&old.identity_match.trim()&&norm(old.registration)===reg&&norm(old.official_make)===norm(data.make)&&norm(old.official_model)===norm(data.model);
     if(!lookup&&(norm(data.make)!==norm(v.make)||(!modelMatches(data.model,v.model)&&!verifiedAlias)))return reply({error:'Vehicle identity requires review — DVSA: '+[data.registration,data.make,data.model].join(' '),provider_vehicle:{registration:data.registration,make:data.make,model:data.model}},409);
     return reply({...data,official_make:data.make,official_model:data.model,...(verifiedAlias?{identity_match:old.identity_match}:{})});
    }
    dvsaFailure=official;
   }else dvsaFailure={status:502,error:'DVSA server lookup unavailable'};
  }catch{dvsaFailure={status:502,error:'DVSA lookup timed out or connection failed',retryable:true};}
 }
 const key=Deno.env.get('GETFREECARCHECK_API_KEY');
 if(!key){
  const status=[400,404,429,502,503].includes(dvsaFailure.status)?dvsaFailure.status:502;
  return reply({error:typeof dvsaFailure.error==='string'?dvsaFailure.error:'DVSA lookup failed',provider_status:dvsaFailure.provider_status??null,retryable:dvsaFailure.retryable===true},status);
 }
 stage='GetFreeCarCheck connection';
 const controller=new AbortController();const timeout=setTimeout(()=>controller.abort(),20000);
 let up:Response;try{up=await fetch('https://api.getfreecarcheck.co.uk/v1/vehicles/'+reg+'/check',{headers:{'X-Api-Key':key,Accept:'application/json'},signal:controller.signal,redirect:'error'});}finally{clearTimeout(timeout);}
 if(!up.ok){const messages:Record<number,string>={401:'Provider API key missing or inactive',402:'Provider monthly lookup allowance used up',404:'No MOT record for this registration',429:'Provider rate limit reached',503:'Provider capacity unavailable'};return reply({error:messages[up.status]||'Vehicle provider returned HTTP '+up.status,provider_status:up.status},up.status===404?404:up.status===429?429:502);}
 stage='GetFreeCarCheck response format';
 const j=await up.json(),d=j.data;if(!d||typeof d!=='object')return reply({error:'Provider returned no vehicle data'},502);
 const car=d.vehicle||{},actualReg=norm(car.registration??car.reg??d.registration??d.reg),make=String(car.make??''),model=String(car.model??'');
 if(lookup && actualReg===reg && make.trim() && model.trim())return reply({registration:reg,make,model,source:'GetFreeCarCheck'});
 if(lookup||actualReg!==reg||norm(make)!==norm(v.make)||norm(model)!==norm(v.model))return reply({error:'Vehicle identity requires review — provider: '+[actualReg,make,model].filter(Boolean).join(' '),provider_vehicle:{registration:actualReg,make,model}},409);
 const expiry=date(car.mot?.expiry??d.mot?.expiry);
 const tests=Array.isArray(d.mot?.tests)?d.mot.tests:[];
 const candidates=tests.filter((t:any)=>t&&typeof t==='object').map((t:any)=>({date:date(t.date),miles:t.miles})).filter((t:any)=>t.date&&t.miles!==null&&t.miles!==undefined&&t.miles!==''&&Number.isInteger(Number(t.miles))&&Number(t.miles)>=0&&Number(t.miles)<=2000000).sort((a:any,b:any)=>b.date.localeCompare(a.date));
 const last=candidates[0]||null;
 const recalls=Array.isArray(d.recalls)?d.recalls:Array.isArray(d.recalls?.recalls)?d.recalls.recalls:null;
 return reply({registration:reg,make,model,checked_at:new Date().toISOString(),mot_expiry:expiry,mot_status:typeof car.mot?.status==='string'?car.mot.status:null,last_mot_mileage:last?Number(last.miles):null,last_mot_date:last?.date??null,possible_recalls:recalls?recalls.length:null,recall_notices:recalls?recalls.filter((x:any)=>x&&typeof x==='object').slice(0,30).map((x:any)=>({reference:String(x.reference??x.recallNumber??'').slice(0,80),description:String(x.description??x.defect??x.reason??'').slice(0,400)})):[],source:'GetFreeCarCheck',recall_caveat:'Model/build-date notices only. Confirm outstanding recalls by VIN with manufacturer.'});
 }catch(e){const kind=e instanceof Error&&e.name==='AbortError'?'request timed out':e instanceof SyntaxError?'invalid JSON':'network or data error';return reply({error:stage+' — '+kind,retryable:true},502);}
});