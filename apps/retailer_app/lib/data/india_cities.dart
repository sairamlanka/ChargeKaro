import 'models.dart';

/// Major Indian cities and towns, built into the app so a trip can always be
/// started from a city name, instantly and even when the map place search is
/// down. Coordinates are the city centre (OpenStreetMap), to about 1 km.
const _cities = <(String, String, double, double)>[
  // Andhra Pradesh
  ('Vijayawada', 'Andhra Pradesh', 16.5062, 80.6480),
  ('Visakhapatnam', 'Andhra Pradesh', 17.6868, 83.2185),
  ('Guntur', 'Andhra Pradesh', 16.3067, 80.4365),
  ('Nellore', 'Andhra Pradesh', 14.4426, 79.9865),
  ('Kurnool', 'Andhra Pradesh', 15.8281, 78.0373),
  ('Tirupati', 'Andhra Pradesh', 13.6288, 79.4192),
  ('Rajahmundry', 'Andhra Pradesh', 17.0005, 81.8040),
  ('Kakinada', 'Andhra Pradesh', 16.9891, 82.2475),
  ('Eluru', 'Andhra Pradesh', 16.7107, 81.0952),
  ('Ongole', 'Andhra Pradesh', 15.5057, 80.0499),
  ('Anantapur', 'Andhra Pradesh', 14.6819, 77.6006),
  ('Kadapa', 'Andhra Pradesh', 14.4673, 78.8242),
  ('Chittoor', 'Andhra Pradesh', 13.2172, 79.1003),
  ('Machilipatnam', 'Andhra Pradesh', 16.1875, 81.1389),
  ('Srikakulam', 'Andhra Pradesh', 18.2949, 83.8938),
  ('Vizianagaram', 'Andhra Pradesh', 18.1067, 83.3956),
  ('Amaravati', 'Andhra Pradesh', 16.5131, 80.5165),
  ('Tenali', 'Andhra Pradesh', 16.2430, 80.6400),
  ('Bhimavaram', 'Andhra Pradesh', 16.5449, 81.5212),
  ('Narasaraopet', 'Andhra Pradesh', 16.2346, 80.0493),
  // Telangana
  ('Hyderabad', 'Telangana', 17.3850, 78.4867),
  ('Secunderabad', 'Telangana', 17.4399, 78.4983),
  ('Warangal', 'Telangana', 17.9689, 79.5941),
  ('Karimnagar', 'Telangana', 18.4386, 79.1288),
  ('Nizamabad', 'Telangana', 18.6725, 78.0941),
  ('Khammam', 'Telangana', 17.2473, 80.1514),
  ('Nalgonda', 'Telangana', 17.0575, 79.2671),
  ('Suryapet', 'Telangana', 17.1405, 79.6236),
  ('Mahbubnagar', 'Telangana', 16.7488, 78.0035),
  ('Adilabad', 'Telangana', 19.6641, 78.5320),
  ('Siddipet', 'Telangana', 18.1018, 78.8520),
  ('Kodad', 'Telangana', 16.9978, 79.9653),
  ('Miryalaguda', 'Telangana', 16.8722, 79.5625),
  ('Ramagundam', 'Telangana', 18.7550, 79.4740),
  // Karnataka
  ('Bengaluru', 'Karnataka', 12.9716, 77.5946),
  ('Mysuru', 'Karnataka', 12.2958, 76.6394),
  ('Mangaluru', 'Karnataka', 12.9141, 74.8560),
  ('Hubballi', 'Karnataka', 15.3647, 75.1240),
  ('Belagavi', 'Karnataka', 15.8497, 74.4977),
  ('Kalaburagi', 'Karnataka', 17.3297, 76.8343),
  ('Ballari', 'Karnataka', 15.1394, 76.9214),
  ('Davanagere', 'Karnataka', 14.4644, 75.9218),
  ('Tumakuru', 'Karnataka', 13.3379, 77.1173),
  ('Shivamogga', 'Karnataka', 13.9299, 75.5681),
  // Tamil Nadu
  ('Chennai', 'Tamil Nadu', 13.0827, 80.2707),
  ('Coimbatore', 'Tamil Nadu', 11.0168, 76.9558),
  ('Madurai', 'Tamil Nadu', 9.9252, 78.1198),
  ('Tiruchirappalli', 'Tamil Nadu', 10.7905, 78.7047),
  ('Salem', 'Tamil Nadu', 11.6643, 78.1460),
  ('Tirunelveli', 'Tamil Nadu', 8.7139, 77.7567),
  ('Vellore', 'Tamil Nadu', 12.9165, 79.1325),
  ('Erode', 'Tamil Nadu', 11.3410, 77.7172),
  ('Tiruppur', 'Tamil Nadu', 11.1085, 77.3411),
  ('Thanjavur', 'Tamil Nadu', 10.7870, 79.1378),
  ('Hosur', 'Tamil Nadu', 12.7409, 77.8253),
  // Kerala
  ('Thiruvananthapuram', 'Kerala', 8.5241, 76.9366),
  ('Kochi', 'Kerala', 9.9312, 76.2673),
  ('Kozhikode', 'Kerala', 11.2588, 75.7804),
  ('Thrissur', 'Kerala', 10.5276, 76.2144),
  ('Kannur', 'Kerala', 11.8745, 75.3704),
  ('Kollam', 'Kerala', 8.8932, 76.6141),
  // Maharashtra
  ('Mumbai', 'Maharashtra', 19.0760, 72.8777),
  ('Pune', 'Maharashtra', 18.5204, 73.8567),
  ('Nagpur', 'Maharashtra', 21.1458, 79.0882),
  ('Nashik', 'Maharashtra', 19.9975, 73.7898),
  ('Aurangabad', 'Maharashtra', 19.8762, 75.3433),
  ('Solapur', 'Maharashtra', 17.6599, 75.9064),
  ('Kolhapur', 'Maharashtra', 16.7050, 74.2433),
  ('Navi Mumbai', 'Maharashtra', 19.0330, 73.0297),
  ('Thane', 'Maharashtra', 19.2183, 72.9781),
  ('Nanded', 'Maharashtra', 19.1383, 77.3210),
  ('Amravati', 'Maharashtra', 20.9374, 77.7796),
  // Goa
  ('Panaji', 'Goa', 15.4909, 73.8278),
  // Gujarat
  ('Ahmedabad', 'Gujarat', 23.0225, 72.5714),
  ('Surat', 'Gujarat', 21.1702, 72.8311),
  ('Vadodara', 'Gujarat', 22.3072, 73.1812),
  ('Rajkot', 'Gujarat', 22.3039, 70.8022),
  ('Gandhinagar', 'Gujarat', 23.2156, 72.6369),
  // Rajasthan
  ('Jaipur', 'Rajasthan', 26.9124, 75.7873),
  ('Jodhpur', 'Rajasthan', 26.2389, 73.0243),
  ('Udaipur', 'Rajasthan', 24.5854, 73.7125),
  ('Kota', 'Rajasthan', 25.2138, 75.8648),
  ('Ajmer', 'Rajasthan', 26.4499, 74.6399),
  // Delhi NCR
  ('Delhi', 'Delhi', 28.6139, 77.2090),
  ('New Delhi', 'Delhi', 28.6139, 77.2090),
  ('Gurugram', 'Haryana', 28.4595, 77.0266),
  ('Faridabad', 'Haryana', 28.4089, 77.3178),
  ('Noida', 'Uttar Pradesh', 28.5355, 77.3910),
  ('Ghaziabad', 'Uttar Pradesh', 28.6692, 77.4538),
  // North
  ('Chandigarh', 'Chandigarh', 30.7333, 76.7794),
  ('Ludhiana', 'Punjab', 30.9010, 75.8573),
  ('Amritsar', 'Punjab', 31.6340, 74.8723),
  ('Jalandhar', 'Punjab', 31.3260, 75.5762),
  ('Dehradun', 'Uttarakhand', 30.3165, 78.0322),
  ('Shimla', 'Himachal Pradesh', 31.1048, 77.1734),
  ('Jammu', 'Jammu and Kashmir', 32.7266, 74.8570),
  ('Srinagar', 'Jammu and Kashmir', 34.0837, 74.7973),
  // Uttar Pradesh
  ('Lucknow', 'Uttar Pradesh', 26.8467, 80.9462),
  ('Kanpur', 'Uttar Pradesh', 26.4499, 80.3319),
  ('Agra', 'Uttar Pradesh', 27.1767, 78.0081),
  ('Varanasi', 'Uttar Pradesh', 25.3176, 82.9739),
  ('Prayagraj', 'Uttar Pradesh', 25.4358, 81.8463),
  ('Meerut', 'Uttar Pradesh', 28.9845, 77.7064),
  // Central
  ('Bhopal', 'Madhya Pradesh', 23.2599, 77.4126),
  ('Indore', 'Madhya Pradesh', 22.7196, 75.8577),
  ('Jabalpur', 'Madhya Pradesh', 23.1815, 79.9864),
  ('Gwalior', 'Madhya Pradesh', 26.2183, 78.1828),
  ('Raipur', 'Chhattisgarh', 21.2514, 81.6296),
  // East
  ('Kolkata', 'West Bengal', 22.5726, 88.3639),
  ('Bhubaneswar', 'Odisha', 20.2961, 85.8245),
  ('Cuttack', 'Odisha', 20.4625, 85.8830),
  ('Patna', 'Bihar', 25.5941, 85.1376),
  ('Ranchi', 'Jharkhand', 23.3441, 85.3096),
  ('Jamshedpur', 'Jharkhand', 22.8046, 86.2029),
  ('Guwahati', 'Assam', 26.1445, 91.7362),
];

/// Built-in cities whose name starts with [query] (any word of it), best
/// match first.
List<AreaMatch> builtInCities(String query, {int limit = 4}) {
  final q = query.trim().toLowerCase();
  if (q.length < 2) return const [];
  final hits = [
    for (final (name, state, lat, lng) in _cities)
      if (name.toLowerCase().startsWith(q) || name.toLowerCase().split(' ').any((w) => w.startsWith(q)))
        AreaMatch(label: name, secondary: state, latitude: lat, longitude: lng, fromProvider: true),
  ]..sort((a, b) {
      final ax = a.label.toLowerCase() == q ? 0 : 1;
      final bx = b.label.toLowerCase() == q ? 0 : 1;
      return ax != bx ? ax - bx : a.label.length - b.label.length;
    });
  return hits.take(limit).toList();
}
