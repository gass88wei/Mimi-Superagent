// Draw only after the native view has received mouseDown. No pointer events
// are injected. The ray joins two confirmed endpoints, not a sampled path.
const canvas = document.querySelector('canvas');
const ctx = canvas.getContext('2d');
const painter = createSweep05Renderer(4);
const bitmap = ctx.createImageData(640,640);
let previous = null;
let raf = null;
function hit(x,y) {
  const p=[x,y], last=previous || p, start=performance.now();
  previous=p;
  const dx=x-last[0], dy=y-last[1], span=Math.hypot(dx,dy);
  const pts=[x,y,...last];
  if (raf!==null) cancelAnimationFrame(raf);
  function draw() {
    const elapsed=performance.now()-start;
    const power=Math.max(0,1-elapsed/210);
    const k=span ? Math.min(2.1,span/60)*Math.sqrt(power)/span : 0;
    geometryFromSamples(p,[dx*k,dy*k],[0,0],pts,2,painter.geometry,painter.arc);
    const pulse=elapsed<170 ? Math.sin(Math.PI*elapsed/170)**2 : 0;
    const roi=renderSweep05ToImageData(painter,bitmap,640,640,1,'blue',1-.18*pulse);
    ctx.clearRect(0,0,640,640);
    ctx.putImageData(bitmap,roi.x,roi.y,0,0,roi.width,roi.height);
    raf=power ? requestAnimationFrame(draw) : null;
  }
  draw();
}
