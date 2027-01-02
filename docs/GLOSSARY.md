# Glossary

Name files, screens and functions after these terms.

| Term | Meaning | Not |
|---|---|---|
| Board | The ESP32-C3 with a LoRa radio that a phone pairs with | The word shown to users. Specs and firmware say "node" |
| Frame | One LoRa packet, 200 bytes at most | A Bluetooth message |
| Room | A group chat with a shared password | `#crew`. `#mesh` is the hidden one that carries the public SOS |
| DM | An encrypted chat between two people | A room with two members |
| Announce | A broadcast that tells others who you are and your public key | A chat message |
| Transmitted | The board put the message on the air | Delivered |
| Delivered | The recipient's phone confirmed a DM | Read |
| Room ACK | A nearby phone confirmed that it heard your room message | Everyone in the room got it |
| Thumbnail | A tiny picture sent over LoRa in a DM | A full photo |
| Urgent message | A message that keeps alerting until it is opened | An SOS |
| SOS | A repeated distress call with your position, to everyone or one group | An urgent message |
| Bridge | A phone with a working board that carries frames between Bluetooth and LoRa for others | A board that relays |
| Envelope | The LoRa frame a bridge puts somebody else's frame in | Encryption: the inside is already sealed |
| Courier | A phone that keeps a sealed DM for somebody out of reach and passes it on later | A bridge |
| Location list | Several people's live positions in one group, sent by one bridge | A live share |
| Demo board | A fake board inside the app, for use without hardware | A real board in a test mode |
| Relay (internet) | A public Nostr server that passes on and keeps locked notes | A board that relays. Specs say "internet relay" |
| Mailbox | The name a note for one group or person has on internet relays, for one day | A chat |
| Door | The board whose owner's phone brought somebody's messages to LoRa | A relay |
