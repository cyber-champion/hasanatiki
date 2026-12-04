// Timing and presentation are shared by every exercise. Account rewards use a server ticket.
window.startLessonDateBonus = function (api) {
  "use strict";
  const delay = () => 240 + Math.floor(Math.random() * 181);
  let scope = "", remaining = 0, pending = false, visible = null, expiry = 0;
  let activeAt = Date.now(), lastTick = performance.now(), lastSave = 0;
  function remove() {
    if (visible) visible.remove();
    visible = null;
    clearTimeout(expiry);
  }
  function persist() {
    if (scope) api.store.set("date-delay:"+scope, remaining);
  }
  function same(ctx) {
    const current = api.context();
    return !document.hidden && current && current.scope === ctx.scope && current.task === ctx.task;
  }
  function position(button) {
    const margin = 10, size = 52, width = document.documentElement.clientWidth, height = window.innerHeight;
    if (width < size+2*margin || height < size+2*margin) return false;
    const avoid = [...document.querySelectorAll("button,a,input,textarea,canvas,select,audio,summary,[role=button],[contenteditable=true],.ordc,.lopt")].filter(e=>e!==button)
      .map(e=>e.getBoundingClientRect()).filter(r=>r.width && r.height && r.bottom>0 && r.top<height);
    for (let attempt=0; attempt<90; attempt++) {
      const x=margin+Math.random()*(width-size-2*margin), y=margin+Math.random()*(height-size-2*margin);
      if (avoid.some(r=>x<r.right+4 && x+size>r.left-4 && y<r.bottom+8 && y+size>r.top-8)) continue;
      button.style.left=Math.round(x)+"px"; button.style.top=Math.round(y)+"px"; return true;
    }
    return false;
  }
  async function offer(ctx) {
    pending = true;
    try {
      const btn=document.createElement("button");
      btn.type="button"; btn.className="lesson-date"; btn.setAttribute("aria-label","Поймать бонусный финик");
      btn.innerHTML='<span aria-hidden="true"></span>';
      if (!position(btn)) {remaining=12; return;}
      const ticket=await api.offer(ctx);
      if (!ticket || !same(ctx) || !position(btn)) return;
      const until=performance.now()+10000;
      btn.onclick=async function () {
        if (visible!==btn || performance.now()>=until || !same(ctx)) {remove();return;}
        remove();
        await api.collect(ctx,ticket);
      };
      visible=btn; btn.dataset.task=ctx.task; document.body.appendChild(btn);
      expiry=setTimeout(remove,10000);
    } catch (_) { /* An unavailable bonus never interrupts a lesson. */ }
    finally {pending=false;}
  }
  function tick() {
    const now=performance.now(), elapsed=Math.min(1.5,(now-lastTick)/1000);
    lastTick=now;
    const ctx=api.context();
    if (document.hidden || !ctx) {remove();return;}
    if (scope!==ctx.scope) {
      remove();persist();scope=ctx.scope;
      remaining=api.store.get("date-delay:"+scope,null);
      if (!Number.isFinite(remaining)||remaining<=0) remaining=delay();
      persist();
    }
    if (visible && visible.dataset.task!==ctx.task) remove();
    if (pending||visible||Date.now()-activeAt>75000) return;
    remaining-=elapsed;
    if(remaining<=0){remaining=delay();persist();offer(ctx);}
    if(now-lastSave>10000){persist();lastSave=now;}
  }
  for(const event of ["keydown","pointerdown","scroll"])document.addEventListener(event,()=>{activeAt=Date.now();},{passive:true,capture:true});
  window.addEventListener("hashchange",remove);
  window.addEventListener("resize",remove);
  document.addEventListener("visibilitychange",()=>{lastTick=performance.now();if(document.hidden){remove();persist();}});
  window.addEventListener("pagehide",()=>{remove();persist();});
  setInterval(tick,1000);
};
