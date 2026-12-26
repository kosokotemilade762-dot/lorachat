import 'phone_transport.dart';

/// Web preview: no Bluetooth, so phone mode isn't offered there.
PhoneTransport createPhoneTransport() =>
    throw UnsupportedError('No Bluetooth here');
