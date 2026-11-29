import 'package:flutter/foundation.dart';

/// The bundled common-password list (common_passwords.dart) is from
/// SecLists; its MIT notice is shown in the app's licences page. Cloud
/// build only (registered from cloud_backup_entry.dart).
const kSecListsLicense = '''MIT License

Copyright (c) 2018 Daniel Miessler

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.''';

const kSecListsPackage = 'SecLists (common passwords list)';

bool _registered = false;

/// Adds the SecLists notice to [LicenseRegistry], once.
void registerCloudLicenses() {
  if (_registered) return;
  _registered = true;
  LicenseRegistry.addLicense(() => Stream.value(
      const LicenseEntryWithLineBreaks([kSecListsPackage], kSecListsLicense)));
}
