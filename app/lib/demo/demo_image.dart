import 'dart:convert';
import 'dart:typed_data';

/// A 64×48 lossy WebP sunset (306 bytes, 3 chunks) that demo people send
/// you (same file as test/media/fixtures/sunset_64x48.webp).
final Uint8List demoThumbnail = base64Decode(
  'UklGRioBAABXRUJQVlA4IB4BAACQCACdASpAADAAPqFIlUmmJSIhN/jqqMAUCWYAyjOc'
  'xy/M0tSl1RvAt40r+8o79DT3XVZx/r9x8KOKryRH867jk3RJpPCrfNkWzc64IAD+505u'
  'I3/wErCilX/8tgFppFHIk0b2mjG9j55UAQXf8KJRjwE0Z7gR7H3Oa7H5LkwfcGaC+dHO'
  'EOaBRj9Slw6O4ll7wh8/D4OxxALQkMthd+YM2zTkQAKR59oN7vvASKdIV/phm0+L+iX+'
  '3vu27vWvbquSNGMNVbuITaGYJaybmrGbowgOmxphkM8qU+/j5ePx57pTvvEwZnouFpa7'
  '+VEVEesa8GGDt+q6JYdZ7Lg3Xwh5HojgAWVk2tfzScsb7ienx5Bxim0ygjxz0daJRVAA',
);

const demoThumbnailWidth = 64;
const demoThumbnailHeight = 48;
