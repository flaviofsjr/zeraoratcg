// Devolve a localidade aproximada do visitante a partir dos cabeçalhos de geolocalização da Vercel.
// Não guarda nem devolve o IP. Usado pelo fichário (binder.html) para o rastreamento de uso.
module.exports = function handler(req, res) {
  var h = req.headers || {};
  function dec(v) { try { return v ? decodeURIComponent(String(v)) : null; } catch (e) { return String(v); } }
  res.setHeader('Cache-Control', 'no-store');
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.end(JSON.stringify({
    city: dec(h['x-vercel-ip-city']),
    region: dec(h['x-vercel-ip-country-region']),
    country: dec(h['x-vercel-ip-country'])
  }));
};
