/// Countries by their code, for artists.
library;

/// English names of the codes artists come with.
const kCountryNames = {
  'GR': 'Greece', 'US': 'United States', 'GB': 'United Kingdom', //
  'FR': 'France', 'DE': 'Germany', 'IT': 'Italy', 'ES': 'Spain',
  'SE': 'Sweden', 'NO': 'Norway', 'FI': 'Finland', 'DK': 'Denmark',
  'NL': 'Netherlands', 'BE': 'Belgium', 'IE': 'Ireland', 'PT': 'Portugal',
  'CA': 'Canada', 'AU': 'Australia', 'NZ': 'New Zealand', 'JP': 'Japan',
  'KR': 'South Korea', 'CN': 'China', 'TW': 'Taiwan', 'IN': 'India',
  'BR': 'Brazil', 'AR': 'Argentina', 'MX': 'Mexico', 'CL': 'Chile',
  'CO': 'Colombia', 'JM': 'Jamaica', 'CU': 'Cuba', 'NG': 'Nigeria',
  'ZA': 'South Africa', 'GH': 'Ghana', 'KE': 'Kenya', 'ET': 'Ethiopia',
  'MA': 'Morocco', 'SN': 'Senegal', 'EG': 'Egypt', 'IL': 'Israel',
  'TR': 'Türkiye', 'RU': 'Russia', 'UA': 'Ukraine', 'PL': 'Poland',
  'CZ': 'Czechia', 'HU': 'Hungary', 'RO': 'Romania', 'RS': 'Serbia',
  'HR': 'Croatia', 'BG': 'Bulgaria', 'CH': 'Switzerland', 'AT': 'Austria',
  'IS': 'Iceland', 'CV': 'Cape Verde', 'CY': 'Cyprus', 'AL': 'Albania',
  'HK': 'Hong Kong', 'SG': 'Singapore', 'TH': 'Thailand',
  'PH': 'Philippines', 'ID': 'Indonesia', 'MY': 'Malaysia', 'VN': 'Vietnam',
  'PR': 'Puerto Rico',
};

/// What the country with code [cc] is called.
String countryLabel(String? cc) {
  if (cc == null || cc.isEmpty) return '—';
  return kCountryNames[cc.toUpperCase()] ?? cc.toUpperCase();
}
