# Feature map: how to reach everything

Update this in the pull request that adds, moves or renames a screen. Paths are under `app/`.

- **Run the app without a board:** `cd app && flutter run -d web-server --web-port 8080 --web-hostname 0.0.0.0`
  (always the demo board). On a phone: Board → **Use the demo board**. Demo room `#crew`, password
  `backstage`.
- **Screenshots:** `cd app && FLUTTER_ROOT=~/flutter flutter test test_screens --dart-define=SHOTS=/some/dir`
- **Simulator:** `cmake -S tools/sim -B build/sim && cmake --build build/sim && ./build/sim/lorachat_sim --help`

Tabs, left to right: Chats, People, Map, Board, Settings (`lib/ui/screens/app_shell.dart`).

| Feature | How to reach it | Code | Tests |
|---|---|---|---|
| Tutorial and nickname | First start; again from Settings → Help | `lib/ui/screens/tutorial_screen.dart`, `onboarding_screen.dart` | `test/ui/tutorial_test.dart`, `app_flow_test.dart` |
| Chat list, search, pinned chats | Chats | `lib/ui/screens/chats_screen.dart` | `test/ui/chats_list_test.dart`, `inbox_flow_test.dart` |
| New message, join a room | Chats → "New message" button | `lib/ui/screens/new_message_sheet.dart`, `join_room_sheet.dart` | `test/ui/rooms_flow_test.dart` |
| Folders | Chats → "Folders" button | `lib/ui/screens/folders_sheet.dart` | `test/ui/sheets_test.dart`, `test/chat/inbox_tools_test.dart` |
| Chat | Chats → tap a chat | `lib/ui/screens/thread_screen.dart`, `lib/ui/widgets/composer.dart`, `message_bubble.dart` | `test/chat/chat_service_test.dart`, `test/ui/message_bubble_test.dart` |
| Urgent, effects, hidden, disappearing | Chat → long-press send | `lib/ui/screens/send_options_sheet.dart`, `lib/ui/widgets/message_effects.dart` | `test/chat/urgent_test.dart`, `test/ui/chat_features_flow_test.dart` |
| Pictures and full photos | Direct chat → "Send a picture" | `lib/ui/screens/thumbnail_sheet.dart`, `lib/ui/widgets/full_photo.dart`, `lib/media/`, `lib/link/photo_exchange.dart` | `test/ui/sheets_test.dart`, `test/ui/photo_flow_test.dart`, `test/chat/photo_dm_test.dart`, `test/media/`, `test/chat/image_dm_test.dart` |
| Polls | Room → "Send a poll" | `lib/ui/screens/poll_sheet.dart`, `lib/ui/widgets/poll_bubble.dart` | `test/ui/sheets_test.dart`, `test/chat/chat_features_test.dart` |
| Share location | Chat → "Share location" | `lib/ui/screens/share_location_sheet.dart`, `lib/location/` | `test/chat/location_test.dart` |
| Room invite | Room → "Invite with a QR code" | `lib/ui/screens/room_invite_sheet.dart`, `lib/chat/room_invite.dart` | `test/ui/rooms_flow_test.dart`, `test/chat/room_invite_test.dart` |
| Chat options and style | Chat → "Chat options", or long-press a chat | `lib/ui/screens/chat_options_sheet.dart`, `chat_style_screen.dart` | `test/ui/inbox_flow_test.dart` |
| People, contact | People → tap a person | `lib/ui/screens/people_screen.dart`, `contact_screen.dart` | `test/ui/people_flow_test.dart` |
| My code, scan a code | People → "My code" or "Scan a code" | `lib/ui/screens/my_code_screen.dart`, `scan_screen.dart`, `lib/scan/` | `test/ui/rooms_flow_test.dart`, `test/scan/`, `test/crypto/verify_code_test.dart` |
| Map, save an area | Map → "Save this area for offline use" | `lib/ui/screens/map_screen.dart`, `lib/map/` | `test/ui/map_flow_test.dart`, `sheets_test.dart` (download), `test/map/` |
| Places: marks for a group, meet-ups, Find a place | Map → hold a spot on the street map, or "Places" → "Mark where I am" (you need a room) | `lib/ui/screens/add_place_sheet.dart`, `places_sheet.dart`, `lib/chat/service/places.dart`, `place_sync.dart` | `test/ui/places_flow_test.dart`, `test/chat/places_test.dart`, `places_sync_test.dart`, `meet_up_test.dart` |
| SOS to everyone | Map → SOS button | `lib/ui/screens/sos_screen.dart`, `lib/location/location_service.dart` | `test/chat/location_test.dart`, `test/ui/map_flow_test.dart` |
| SOS to one group | Room → "Chat options" | `lib/ui/screens/group_sos_sheet.dart` | `test/chat/group_sos_test.dart` |
| Find a person | Map → tap a person | `lib/ui/screens/person_location_sheet.dart`, `find_screen.dart` | `test/ui/map_flow_test.dart` |
| Connect a board, demo switch, radio | Board | `lib/ui/screens/board_screen.dart`, `radio_test_screen.dart`, `lib/link/` | `test/ui/board_ble_test.dart`, `test/link/` |
| Pair a board, or a second phone | Board → "Pair board"; hold BOOT for 3 s for a second phone | `lib/link/ble_node_link.dart`, `firmware/lorachat_fw/ble_phone.cpp`, `src/mesh_core/phone_gate.h` | `test/link/ble_node_link_test.dart`, `firmware/tests/phone_gate_test.cpp` |
| Bluetooth mode (no board) | Board → "Bluetooth mode" (not in the web preview) | `lib/ui/screens/board_screen.dart`, `lib/link/phone_mesh_link.dart` | `test/link/phone_mesh_link_test.dart`, `test/link/two_networks_test.dart`, `test/ui/board_ble_test.dart` |
| Offer to switch, and "How it works" | Turn the board off and wait 30 s; also Settings → "How Bluetooth mode works" | `lib/link/phone_offer.dart`, `lib/ui/widgets/phone_offer_card.dart`, `lib/ui/screens/phone_mode_help_screen.dart` | `test/ui/phone_offer_test.dart` |
| Messages through other phones | Three phones in Bluetooth mode, the outer two out of range | `lib/link/phone_mesh_link.dart` | `test/link/phone_relay_test.dart` |
| Through a friend's board to LoRa | One phone in Bluetooth mode near one with a board; switch: Settings → "Help nearby phones reach LoRa" | `lib/link/mesh_bridge.dart`, `lib/protocol/bridge_payload.dart` | `test/chat/hybrid_mesh_test.dart`, `test/ui/hybrid_flow_test.dart` |
| Messages over the internet | The card at the first start; Settings → "Use the internet"; one group: Chat options → "Radio only" | `lib/net/`, `lib/chat/service/internet.dart`, `lib/ui/widgets/internet_notice.dart` | `test/net/`, `test/chat/internet_test.dart`, `test/ui/internet_flow_test.dart`, `test_live/` |
| One phone with signal helps the group | A phone with a board and internet; Settings → "Help friends without signal" | `lib/chat/service/internet.dart`, `lib/link/mesh_bridge.dart` (`Doors`) | `test/chat/internet_bridge_test.dart` |
| How much you helped today | Board, once your phone passed on a message of somebody else | `lib/link/helped.dart`, `lib/ui/widgets/helped_line.dart` | `test/link/helped_test.dart`, `test/ui/helped_line_test.dart` |
| Carried private messages | Write a DM to somebody out of reach, with another phone near | `lib/link/couriers.dart` | `test/chat/courier_test.dart` |
| Group positions over LoRa ("via Sam") | Share live in a group; Map → tap a person | `lib/chat/service/location_lists.dart`, `lib/protocol/location_list.dart` | `test/chat/location_list_test.dart` |
| Location and SOS to phones nearby | Map → SOS, or share live in a chat, with a phone near | `lib/location/location_service.dart` | `test/link/phone_sos_test.dart` |
| Settings, my profile, blocked people | Settings | `lib/ui/screens/settings_screen.dart`, `demo_controls.dart`, `my_profile_screen.dart`, `blocked_screen.dart` | `test/ui/settings_flow_test.dart`, `sheets_test.dart` (blocked), `profile_flow_test.dart` |
| Design gallery (not a photo gallery) | Settings, near the end | `lib/ui/screens/gallery_screen.dart` | |
| Mood rings, preview only | Settings → Design gallery → "See the mood rings" | `lib/ui/screens/mood_preview_screen.dart`, `lib/ui/widgets/mood_ring.dart` | `test/ui/mood_ring_test.dart`, `mood_preview_test.dart` |
| Android Home Screen widgets | Home Screen of the phone | `lib/home_widgets/`, `HomeWidgets.kt` | `test/ui/home_widgets_test.dart` |

Not reachable from the screen: message formats (`lib/protocol/`, `firmware/lorachat_fw/src/mesh_core/`)
and encryption (`lib/crypto/`). Their tests are `test/protocol/`, `test/crypto/` and `firmware/tests/`.

**Not verifiable without the owner:** Bluetooth, radio, camera, GPS, compass, vibration, notifications
and Home Screen widgets.
