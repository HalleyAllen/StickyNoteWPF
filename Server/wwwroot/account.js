'use strict';
const $ = id => document.getElementById(id);
let csrf, me, selected, action;
function message(text, error=false){$('message').textContent=text;$('message').classList.toggle('error',error);}
async function api(path, body){
 const r=await fetch('web/'+path,{method:body===undefined?'GET':'POST',credentials:'same-origin',headers:body===undefined?{}:{'Content-Type':'application/json','X-CSRF-Token':csrf},body:body===undefined?undefined:JSON.stringify(body)});
 if(!r.ok){if(r.status===401&&path!=='login')signedOut();let text=r.status===429?'操作过于频繁，请稍后再试。':'操作失败，请重试。';try{text=(await r.json()).message||text;}catch{}const error=Error(text);error.status=r.status;throw error;}
 return r.status===204?null:r.json();
}
function signedOut(){$('login').hidden=false;$('workspace').hidden=true;$('logout').hidden=true;me=null;tab(false);$('detail').hidden=true;}
function size(bytes){return bytes<1024?bytes+' B':(bytes/1024).toFixed(1)+' KiB';}
function date(n){return n?new Date(n*1000).toLocaleString('zh-CN'):'未知（旧数据或尚未上传）';}
function node(tag,text,cls){const e=document.createElement(tag);if(text!==undefined)e.textContent=text;if(cls)e.className=cls;return e;}
function button(text,fn,cls){const b=node('button',text,cls);b.type='button';b.onclick=()=>run(fn,b);return b;}
async function run(fn,b){if(b)b.disabled=true;try{await fn();}catch(e){message(e.message,true);if($('confirmDialog').open)$('dialogError').textContent=e.message;}finally{if(b)b.disabled=false;}}
async function refresh(){
 me=await api('me');$('login').hidden=true;$('workspace').hidden=false;$('logout').hidden=false;$('adminTab').hidden=!me.isAdmin;
 $('myName').textContent=me.username+(me.isAdmin?' · 管理员':' · 我的账号');$('stats').replaceChildren();
 for(const [v,k] of [[me.revision,'同步版本'],[size(me.bytes),'快照用量'],[me.sessions,'有效会话'],[date(me.updatedAt),'最近上传']]){const d=node('div',undefined,'stat');d.append(node('strong',String(v)),node('span',k));$('stats').append(d);}
 await sessions('mySessions','sessions');
}
async function sessions(container,path){const list=await api(path);const host=$(container);host.replaceChildren();if(!list.length)host.append(node('p','暂无有效会话。'));for(const s of list){const row=node('div',undefined,'session'),info=node('div');info.append(node('strong',(s.kind==='web'?'网页':'Windows / 同步客户端')+(s.current?' · 当前会话':'')),node('p','创建：'+date(s.createdAt)),node('p','到期：'+date(s.expiresAt)));row.append(info,button('撤销',async()=>{await api(path+'/revoke',{sessionId:s.id});message('会话已撤销。');if(s.current){signedOut();}else{await sessions(container,path);}}));host.append(row);}}
async function users(){const q=new FormData($('searchForm')).get('q')||'';const rows=await api('admin/users?q='+encodeURIComponent(q));$('accountCount').textContent=rows.length>200?'匹配超过 200 个账号，请缩小搜索范围。':`找到 ${rows.length} 个账号`;$('users').replaceChildren();for(const u of rows.slice(0,200)){const tr=node('tr');for(const val of [u.username+(u.isAdmin?' · 管理员':''),u.disabled?'已禁用':'可用',u.revision,date(u.updatedAt),size(u.bytes),u.sessions])tr.append(node('td',String(val)));const cell=node('td');cell.append(button('管理',()=>details(u)));tr.append(cell);$('users').append(tr);}if(!rows.length){const tr=node('tr');const td=node('td','没有匹配的账号。');td.colSpan=7;tr.append(td);$('users').append(tr);}}
async function details(u){selected=u;const host=$('detail');host.hidden=false;host.replaceChildren(node('h2',u.username+' · 账号管理'),node('p','重置密码会撤销全部会话。删除操作无法恢复；客户端本地数据不会因此被删除。'));const actions=node('div',undefined,'actions');if(!u.isAdmin){actions.append(button(u.disabled?'启用账号':'禁用账号',()=>confirmAction(u.disabled?'启用账号':'禁用账号',u.disabled?'启用后需要重新登录。':'此账号的所有现有会话将立即失效。',null,async()=>{await api(`admin/users/${u.id}/disabled`,{disabled:!u.disabled});await users();host.hidden=true;})));}actions.append(button('重置密码',()=>confirmAction('重置密码','为 '+u.username+' 设置新密码，并撤销全部登录会话。','新密码（10–128 位）',async value=>{await api(`admin/users/${u.id}/password`,{newPassword:value});await users();host.hidden=true;},'password')));if(!u.isAdmin)actions.append(button('删除账号与快照',()=>confirmAction('永久删除账号','将永久删除账号 '+u.username+'、全部会话和最新同步快照。输入完整用户名确认。','确认用户名',async value=>{await api(`admin/users/${u.id}/delete`,{confirmation:value});await users();host.hidden=true;}),'danger'));host.append(actions,node('h3','有效登录会话'));const list=node('div');list.id='detailSessions';host.append(list);await sessions('detailSessions',`admin/users/${u.id}/sessions`);host.focus();}
function confirmAction(title,description,label,fn,type='text'){action=fn;$('dialogError').textContent='';$('actionTitle').textContent=title;$('actionDescription').textContent=description;$('actionLabel').hidden=!label;$('actionText').textContent=label||'';$('actionInput').required=!!label;$('actionInput').type=type;$('actionInput').value='';$('actionInput').minLength=type==='password'?10:1;$('actionInput').maxLength=type==='password'?128:40;$('actionInput').autocomplete=type==='password'?'new-password':'off';$('confirmDialog').showModal();}
$('cancelAction').onclick=()=>$('confirmDialog').close();
$('actionForm').onsubmit=e=>{e.preventDefault();run(async()=>{await action($('actionInput').value);$('confirmDialog').close();message('操作已完成。');},$('submitAction'));};
$('loginForm').onsubmit=e=>{e.preventDefault();run(async()=>{await api('login',Object.fromEntries(new FormData(e.target)));e.target.reset();await refresh();message('登录成功。');},e.submitter);};
$('passwordForm').onsubmit=e=>{e.preventDefault();run(async()=>{await api('password',Object.fromEntries(new FormData(e.target)));e.target.reset();signedOut();message('密码已更新，全部会话已撤销。请重新登录。');},e.submitter);};
$('logout').onclick=()=>run(async()=>{await api('logout',{});signedOut();$('detail').hidden=true;message('已退出登录。');});
$('revokeOthers').onclick=()=>run(async()=>{await api('sessions/revoke-others',{});await refresh();message('其他会话已撤销。');});
function tab(admin){$('self').hidden=admin;$('admin').hidden=!admin;$(admin?'adminTab':'selfTab').setAttribute('aria-current','page');$(admin?'selfTab':'adminTab').removeAttribute('aria-current');}
$('selfTab').onclick=()=>run(async()=>{tab(false);await refresh();});
$('adminTab').onclick=()=>run(async()=>{tab(true);await users();});
$('searchForm').onsubmit=e=>{e.preventDefault();run(users,e.submitter);};
run(async()=>{csrf=(await api('csrf')).token;try{await refresh();}catch(e){if(e.status!==401)throw e;message('请输入账号和密码。');}});





