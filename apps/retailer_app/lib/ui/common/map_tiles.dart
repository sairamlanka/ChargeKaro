/// One place for the customer app's map tiles.
///
/// India requires maps shown to Indian users to use the official boundary
/// (all of Jammu & Kashmir and Ladakh, including the areas administered by
/// Pakistan and China, and Arunachal Pradesh, inside India). OpenStreetMap's
/// standard tiles draw the line of control instead, so they are only a
/// fallback for development.
///
/// Order:
/// 1. MAP_TILE_URL (any tile service you configure, with MAP_TILE_ATTRIBUTION).
/// 2. TOMTOM_MAP_KEY set: TomTom raster tiles with the India political view
///    (`view=IN`). TomTom has a free daily allowance.
/// 3. Neither: OpenStreetMap (development only, wrong India border).
library;

const _customUrl = String.fromEnvironment('MAP_TILE_URL');
const _customAttribution = String.fromEnvironment('MAP_TILE_ATTRIBUTION');
const _tomTomKey = String.fromEnvironment('TOMTOM_MAP_KEY');

const _osmUrl = 'https://tile.openstreetmap.org/{z}/{x}/{y}.png';

/// True when tiles come from a service that shows India's official border.
const mapShowsIndiaView = _customUrl != '' || _tomTomKey != '';

const String mapTileUrl = _customUrl != ''
    ? _customUrl
    : _tomTomKey != ''
        ? 'https://api.tomtom.com/map/1/tile/basic/main/{z}/{x}/{y}.png?view=IN&language=en-GB&key=$_tomTomKey'
        : _osmUrl;

const String mapTileAttribution = _customUrl != ''
    ? (_customAttribution == '' ? '© Map data providers' : _customAttribution)
    : _tomTomKey != ''
        ? '© TomTom'
        : '© OpenStreetMap contributors';
