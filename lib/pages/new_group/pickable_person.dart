// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/pages/new_private_chat/network_search.dart';
import 'package:matrix/matrix.dart';

/// LJ fork: someone to pick for a group, with every way to reach them.
class PickablePerson {
  final String name;
  final List<NetworkHit> contacts;
  final List<Profile> matrixUsers = [];

  PickablePerson(this.name, this.contacts);

  Uri? get avatar =>
      contacts.map((c) => c.avatar).nonNulls.firstOrNull ??
      matrixUsers.map((u) => u.avatarUrl).nonNulls.firstOrNull;

  List<Object> get options => [...contacts, ...matrixUsers];

  /// One entry per name. Only contact-list entries and [knownUsers] are
  /// joined: anyone can take a contact's name, so a stranger found by a search
  /// must not turn up as one of that contact's addresses.
  static List<PickablePerson> group(
    Iterable<NetworkHit> contacts,
    Iterable<Profile> knownUsers,
  ) {
    String key(String name) => name.trim().toLowerCase();
    final people = <PickablePerson>[];
    final byName = <String, PickablePerson>{};
    for (final contact in contacts) {
      final known = contact.inContactList ? byName[key(contact.name)] : null;
      if (known != null) {
        known.contacts.add(contact);
        continue;
      }
      final person = PickablePerson(contact.name, [contact]);
      people.add(person);
      if (contact.inContactList) byName[key(contact.name)] = person;
    }
    for (final user in knownUsers) {
      byName[key(user.displayName ?? '')]?.matrixUsers.add(user);
    }
    return people;
  }
}
