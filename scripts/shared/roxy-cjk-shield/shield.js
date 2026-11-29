(() => {
  const CJK_FONT_RE =
    /^(?:microsoft\s*yahei(?:\s*ui)?|microsoft\s*jhenghei(?:\s*ui)?|simsun(?:-extb)?|nsimsun|simhei|kaiti|fangsong|dengxian|pingfang\s*(?:sc|tc|hk)|hiragino\s*sans\s*gb|stheiti|stsong|stkaiti|stfangsong|songti\s*(?:sc|tc)|source\s*han\s*(?:sans|serif)\s*(?:cn|sc|tw|tc|hk)?|noto\s*(?:sans|serif)\s*cjk\s*(?:sc|tc|hk|jp|kr)?|wenquanyi\s*(?:micro\s*hei|zen\s*hei)|harmonyos\s*sans(?:\s*sc|\s*tc)?|honor\s*sans|misans|oppo\s*sans|vivo\s*sans|alibaba\s*puhuiti|baidu\s*number|dingtalk\s*jinbuti|douyin\s*sans|fzlantingheis-r-gb|wps\s*office|pmingliu(?:-extb)?|mingliu(?:-extb|_hkscs)?|dfkai-sb|youyuan|lishu|stxinwei|stzhongsong|stcaiyun|sthupo|stlishu|stxingkai)$/i;

  function stripCjkFamilies(fontValue) {
    if (typeof fontValue !== 'string') return fontValue;
    const m = fontValue.match(/^(\s*(?:(?:italic|oblique|normal|bold|bolder|lighter|[1-9]00|small-caps)\s+)*\d+(?:\.\d+)?(?:px|pt|em|rem|%|vh|vw|vmin|vmax|ex|ch|cm|mm|in|pc)(?:\s*\/\s*[^\s]+)?\s+)(.+)$/i);
    if (!m) return fontValue;
    const prefix = m[1];
    const parts = m[2].split(',').map((s) => s.trim()).filter(Boolean);
    const filtered = parts.filter((part) => {
      const clean = part.replace(/^['"]+|['"]+$/g, '').trim();
      return !CJK_FONT_RE.test(clean);
    });
    if (filtered.length === parts.length) return fontValue;
    return prefix + (filtered.length > 0 ? filtered.join(', ') : 'sans-serif');
  }

  function patchCanvasProto(Proto) {
    if (!Proto || !Proto.prototype) return;
    const desc = Object.getOwnPropertyDescriptor(Proto.prototype, 'font');
    if (!desc || typeof desc.set !== 'function') return;
    const origSet = desc.set;
    const origGet = desc.get;
    Object.defineProperty(Proto.prototype, 'font', {
      configurable: true,
      enumerable: desc.enumerable,
      get: origGet,
      set: new Proxy(origSet, {
        apply(target, thisArg, argArray) {
          const nextVal = argArray.length > 0 ? stripCjkFamilies(argArray[0]) : argArray[0];
          return Reflect.apply(target, thisArg, [nextVal]);
        },
      }),
    });
  }

  patchCanvasProto(globalThis.CanvasRenderingContext2D);
  patchCanvasProto(globalThis.OffscreenCanvasRenderingContext2D);

  if (globalThis.FontFaceSet && FontFaceSet.prototype && typeof FontFaceSet.prototype.check === 'function') {
    const origCheck = FontFaceSet.prototype.check;
    FontFaceSet.prototype.check = new Proxy(origCheck, {
      apply(target, thisArg, argArray) {
        if (typeof argArray[0] === 'string') {
          const stripped = stripCjkFamilies(argArray[0]);
          if (stripped !== argArray[0]) return false;
        }
        return Reflect.apply(target, thisArg, argArray);
      },
    });
  }
})();
