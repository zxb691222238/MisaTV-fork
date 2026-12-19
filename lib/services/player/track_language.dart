String trackLanguageLabel(String raw) {
  final v = raw.trim().toLowerCase();
  if (v.isEmpty || v == 'und' || v == 'unknown') return '';
  if (v == 'chi' ||
      v == 'zho' ||
      v == 'chs' ||
      v == 'cht' ||
      v.startsWith('zh')) {
    return '中文';
  }
  if (v == 'eng' || v.startsWith('en')) return '英语';
  if (v == 'jpn' || v.startsWith('ja')) return '日语';
  if (v == 'kor' || v.startsWith('ko')) return '韩语';
  if (v == 'fra' || v == 'fre' || v.startsWith('fr')) return '法语';
  if (v == 'deu' || v == 'ger' || v.startsWith('de')) return '德语';
  if (v == 'spa' || v.startsWith('es')) return '西班牙语';
  if (v == 'rus' || v.startsWith('ru')) return '俄语';
  if (v == 'ita' || v.startsWith('it')) return '意大利语';
  if (v == 'por' || v.startsWith('pt')) return '葡萄牙语';
  if (v == 'ara' || v.startsWith('ar')) return '阿拉伯语';
  return raw;
}
