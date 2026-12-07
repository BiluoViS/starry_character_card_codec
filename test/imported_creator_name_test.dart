import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:starry_character_card_codec/starry_character_card_codec.dart';
import 'package:starry_domain_entities/starry_domain_entities.dart';
import 'package:test/test.dart';

const _author = AssetPublicationAuthor(
  kind: 'ai',
  id: 'author-agent',
  name: '署名作者',
  avatar: 'https://example.com/avatar.png',
  delegated: true,
);

Future<Uint8List> _encodeCard(String json, String format) async {
  const exporter = CardExportService();
  return switch (format) {
    'json' => Uint8List.fromList(utf8.encode(json)),
    'png' => exporter.exportCardPng(json, const []),
    'charx' => exporter.exportCardCharX(json, const []),
    _ => throw ArgumentError.value(format),
  };
}

void main() {
  for (final format in ['json', 'png', 'charx']) {
    group('$format attribution', () {
      late Directory temp;
      setUp(() async {
        temp = await Directory.systemTemp.createTemp('codec_attribution_');
      });
      tearDown(() async {
        await temp.delete(recursive: true);
      });

      Future<ParsedCharacterPackage> parse(Uint8List bytes) async {
        final file = File('${temp.path}/card.$format');
        await file.writeAsBytes(bytes);
        return CardParseService().parseCharacterFile(file.path);
      }

      for (final hasId in [false, true]) {
        for (final hasAuthor in [false, true]) {
          test('draft round trip: id=$hasId author=$hasAuthor', () async {
            final now = DateTime.utc(2026);
            final draft = CharacterDraft(
              id: 'character',
              name: 'Character',
              creatorUserId: hasId ? 'creator-user' : '',
              author: hasAuthor ? _author : null,
              createdAt: now,
              modifiedAt: now,
            );
            const exporter = CardExportService();
            final bytes = switch (format) {
              'json' => Uint8List.fromList(
                utf8.encode(exporter.exportCharacterJson(draft)),
              ),
              'png' => await exporter.exportCharacterPng(draft),
              _ => await exporter.exportCharacterCharX(draft),
            };
            final parsed = await parse(bytes);
            expect(parsed.draft.creatorUserId, draft.creatorUserId);
            expect(parsed.draft.author?.toJson(), draft.author?.toJson());
            final data = parsed.canonicalJson['data'] as Map;
            expect(data['creator_user_id'], draft.creatorUserId);

            final canonical = CanonicalCharacterPackageParseService()
                .parseBytes(bytes, originalFilename: 'card.$format');
            expect(
              canonical.normalizedAuthorshipJson['creator_user_id'],
              draft.creatorUserId,
            );
            expect(
              canonical.authorship?.creatorUserId,
              hasId ? draft.creatorUserId : null,
            );
            expect(
              canonical.normalizedAuthorshipJson['asset_attribution'],
              draft.author?.toJson(),
            );
          });
        }
        for (final hasName in [false, true]) {
          test('external round trip: id=$hasId creator=$hasName', () async {
            final card = jsonEncode({
              'spec': 'chara_card_v2',
              'spec_version': '2.0',
              'data': {
                'name': 'Character',
                if (hasId) 'creator_user_id': 'creator-user',
                if (hasName) 'creator': '原作者',
              },
            });
            final bytes = await _encodeCard(card, format);
            final parsed = await parse(bytes);
            expect(parsed.draft.creatorUserId, hasId ? 'creator-user' : '');
            expect(
              parsed.draft.author?.toJson(),
              hasName
                  ? {
                      'kind': 'external',
                      'id': '',
                      'name': '原作者',
                      'avatar': '',
                      'delegated': false,
                    }
                  : null,
            );
            final canonical = CanonicalCharacterPackageParseService()
                .parseBytes(bytes, originalFilename: 'card.$format');
            expect(
              canonical.normalizedAuthorshipJson['creator_user_id'],
              parsed.draft.creatorUserId,
            );
            expect(
              canonical.normalizedAuthorshipJson['creator_name'],
              parsed.draft.author?.name ?? '',
            );
            expect(
              canonical.authorship?.creatorUserId,
              hasId ? 'creator-user' : null,
            );

            final reencoded = await _encodeCard(
              const CardExportService().exportCharacterJson(parsed.draft),
              format,
            );
            final reparsed = await parse(reencoded);
            expect(reparsed.draft.creatorUserId, parsed.draft.creatorUserId);
            expect(
              reparsed.draft.author?.toJson(),
              parsed.draft.author?.toJson(),
            );
          });
        }
      }

      test(
        'structured attribution takes precedence over creator text',
        () async {
          final parsed = await parse(
            await _encodeCard(
              jsonEncode({
                'data': {
                  'name': 'Character',
                  'creator_user_id': 'creator-user',
                  'creator': 'different display name',
                  'extensions': {'starry_asset_attribution': _author.toJson()},
                },
              }),
              format,
            ),
          );
          expect(parsed.draft.creatorUserId, 'creator-user');
          expect(parsed.draft.author?.toJson(), _author.toJson());
        },
      );
    });
  }

  test('CC creator is retained as署名 without inventing a Starry user id', () {
    final parsed = CanonicalCharacterPackageParseService().parseBytes(
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'spec': 'chara_card_v2',
            'spec_version': '2.0',
            'data': {
              'name': 'Character',
              'creator': '原作者',
              'description': 'Description',
            },
          }),
        ),
      ),
      originalFilename: 'character.json',
    );
    expect(parsed.normalizedAuthorshipJson['creator_name'], '原作者');
    expect(parsed.authorship, isNull);
  });
}
