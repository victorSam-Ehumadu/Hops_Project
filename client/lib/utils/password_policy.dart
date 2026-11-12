import 'package:client/utils/profanity_filter.dart';

// Shared password/username rules — used by both sign-up (auth_screen.dart)
// and the in-app "Change Password" flow (account_management_screen.dart)
// so the two can never drift out of sync with each other.

// Username: short enough to fit BLE's tight name budgets (advertisement
// names are capped at 29 bytes total, and a chunk of that is always taken
// by prefixes like "HPS:"/"EMG:" — see hops_constants.dart), long enough
// to actually be distinctive. 3-20 keeps real names/handles comfortable
// while forcing some minimum variety over just "a", "1", etc.
const int kMinUsernameLength = 3;
const int kMaxUsernameLength = 20;

const int kMinPasswordLength = 8;
// No legitimate password needs to be this long — this exists to reject
// someone pasting an arbitrarily large blob (a script, a file's contents)
// into the field before it ever reaches hashing/network code. It is NOT
// what stops that blob from being treated as SQL: nothing typed into any
// field in this app is ever concatenated into a query string. Every write
// this app makes goes through a Supabase RPC call with named, typed
// parameters (see supabase/migrations/*.sql) — Postgres binds those as
// data, never as code, the same structural guarantee a parameterized query
// gives you in any other stack. A password field containing the text
// "'; DROP TABLE profiles; --" is just a password that happens to look
// like SQL; it gets hashed like any other string and the server never
// interprets it as a command.
const int kMaxPasswordLength = 128;

/// Null return means valid. Checked in this order so the first thing a
/// user needs to fix is also the first thing they're told about.
String? validateUsername(String username) {
  final trimmed = username.trim();
  if (trimmed.isEmpty) return "Please enter a username.";
  if (trimmed.length < kMinUsernameLength) {
    return "Username must be at least $kMinUsernameLength characters.";
  }
  if (trimmed.length > kMaxUsernameLength) {
    return "Username must be $kMaxUsernameLength characters or fewer.";
  }
  if (!RegExp(r'^[A-Za-z0-9_]+$').hasMatch(trimmed)) {
    return "Username can only contain letters, numbers, and underscores.";
  }
  // A literal address is already impossible — '@' and '.' are both outside
  // the character class above. This catches the same address with its
  // punctuation swapped for underscores, which is not: "victor_gmail_com"
  // passes every rule so far and then rides the BLE advertisement name to
  // everyone in range, handing out a contactable address with it.
  if (looksLikeEmailAddress(trimmed)) {
    return "Usernames can't be built from an email address — everyone "
        "nearby can see your username.";
  }
  // Your username is attached to every flare, post and message you send,
  // so it is the single most-broadcast piece of text in the app.
  if (containsProfanity(trimmed)) {
    return "That username contains language Hops doesn't allow.";
  }
  return null;
}

final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');

String? validateEmail(String email) {
  final trimmed = email.trim();
  if (trimmed.isEmpty) return "Please enter your email address.";
  if (!_emailPattern.hasMatch(trimmed)) {
    return "That doesn't look like a valid email address.";
  }
  return null;
}

/// The institutional domain Hops accounts belong to.
///
/// Hops is a campus safety app: the mesh is only meaningful among people
/// who are actually on campus, and an account is the one thing tying a
/// real student to a flare, a report or a moderation record. Restricting
/// signup to the university's own domain is what makes "a Hops account is
/// a Richfield student" true rather than aspirational.
const String kInstitutionalEmailDomain = '@my.richfield.ac.za';

/// Addresses allowed to sign up despite not being on the institutional
/// domain.
///
/// TESTING ONLY, and deliberately a short explicit list of full addresses
/// rather than a domain pattern — `@gmail.com` here would reopen signup to
/// everyone, which is the whole thing the restriction exists to prevent.
///
/// Same shape of scoped relaxation as
/// 0009_allow_duplicate_signup_emails_for_testing.sql, for the same
/// reason: there are more test devices than institutional addresses to go
/// around. EMPTY THIS LIST before the app is used by real students. It is
/// mirrored server-side in 0021 — both must be emptied, since either one
/// alone still lets a signup through.
const List<String> kTestEmailAllowlist = <String>[
  'victorsamehumadu@gmail.com',
  'vikkysamehumadu@gmail.com',
];

/// Validates an address that is about to BECOME an account's email —
/// signup and change-email. Not used by forgot-password.
///
/// That split is deliberate and load-bearing: accounts created before this
/// restriction existed have non-institutional addresses, and those people
/// must still be able to reset a password. Putting the domain check inside
/// validateEmail() would have locked every legacy account out of recovery,
/// which is a far worse failure than a loose signup rule.
String? validateAccountEmail(String email) {
  final generic = validateEmail(email);
  if (generic != null) return generic;

  final trimmed = email.trim().toLowerCase();
  if (kTestEmailAllowlist.contains(trimmed)) return null;

  if (trimmed.endsWith(kInstitutionalEmailDomain)) {
    // Institutional addresses are the student number, so the intake year
    // is the first three digits. Checked AFTER the domain, so somebody on
    // the right domain with the wrong prefix gets told about the prefix
    // rather than being told their domain is wrong.
    final localPart =
        trimmed.substring(0, trimmed.length - kInstitutionalEmailDomain.length);

    // Shape first, then cohort. A student number is exactly
    // kStudentNumberLength digits and nothing else — checking the length
    // and the character set before the prefix means "vic@..." is told its
    // address is not a student number, rather than being told its first
    // three characters are the wrong intake year, which would be a
    // confusing thing to say about a name.
    if (localPart.length != kStudentNumberLength ||
        !RegExp(r'^[0-9]+$').hasMatch(localPart)) {
      return "Use your student number — exactly $kStudentNumberLength digits "
          "before the @, like 40212345$kInstitutionalEmailDomain.";
    }

    if (!kAllowedStudentNumberPrefixes.any(localPart.startsWith)) {
      return "Hops is open to student numbers starting "
          "${_prefixesInWords()}. Yours starts with "
          "\"${localPart.substring(0, 3)}\".";
    }
    return null;
  }

  return "Use your Richfield student email "
      "(ending in $kInstitutionalEmailDomain) to create a Hops account.";
}

/// Digits in a Richfield student number, and therefore in the part of an
/// institutional address before the '@'.
///
/// Enforced as an exact length, not a minimum: the local part of these
/// addresses IS the student number, so anything longer or shorter is not
/// one. Checked before [kAllowedStudentNumberPrefixes] so a non-numeric
/// local part is told what the address should look like rather than being
/// told its intake year is wrong.
const int kStudentNumberLength = 9;

/// Student-number prefixes allowed to sign up.
///
/// A Richfield address is the student number, so the first three digits are
/// the intake year — this restricts Hops to current cohorts rather than
/// every address the domain has ever issued.
///
/// Signup only. Sign-in and password reset deliberately do NOT consult this
/// (see validateAccountEmail's own note on that split): an account created
/// under an older prefix must keep working, or adding a year here would
/// silently lock out everybody who came before it.
///
/// Compared with startsWith against the part before the '@'.
const List<String> kAllowedStudentNumberPrefixes = <String>[
  '401', '402', '403', '404',
];

/// "401, 402, 403 or 404" — for the message above, so the list stays the
/// single source of truth and a new prefix cannot be added to the check
/// while the wording still names the old set.
String _prefixesInWords() {
  if (kAllowedStudentNumberPrefixes.length == 1) {
    return kAllowedStudentNumberPrefixes.first;
  }
  final head =
      kAllowedStudentNumberPrefixes.sublist(0, kAllowedStudentNumberPrefixes.length - 1);
  return "${head.join(', ')} or ${kAllowedStudentNumberPrefixes.last}";
}

// Deliberately exact (case-insensitive) matches against the single most
// common leaked/guessed passwords, rather than trying to be a full
// dictionary check — this catches the "12345678"/"password1" class of
// password that a complexity rule alone (which "Password1!" would satisfy)
// completely misses, without needing a network call or a bundled
// multi-megabyte wordlist.
const List<String> _weakPasswordBlocklist = [
  '12345678', '123456789', '1234567890', 'password', 'password1',
  'password123', 'qwerty123', 'qwertyuiop', 'letmein123', 'iloveyou',
  '11111111', '00000000', 'abc12345', 'admin1234', 'welcome123',
  'monkey123', 'football1', 'dragon123', 'master123', 'login1234',
  'starwars1', 'sunshine1', 'princess1', 'trustno1', 'passw0rd',
  'changeme', 'letmein1', 'freedom1', 'whatever1', 'qazwsx123',
];

/// Folds a password down to the form the blocklist is compared against.
///
/// A plain `toLowerCase()` comparison is trivially defeated: "Password1!"
/// is not the string "password1", so the exact match misses it even though
/// it is the same password with the two decorations people reach for
/// first. This strips the decoration and undoes the common character
/// substitutions before comparing:
///
///   - case is folded
///   - everything that is not a letter or digit is removed, so a leading
///     or trailing "!" cannot disguise anything
///   - digits and symbols standing in for letters are mapped back
///
/// Blocklist entries go through exactly the same fold, so the numeric
/// entries ("12345678") still match themselves after substitution.
String _foldForBlocklist(String password) {
  final stripped = password.toLowerCase().replaceAll(RegExp(r'[^a-z0-9@$!]'), '');
  return stripped
      .replaceAll('@', 'a')
      .replaceAll(r'$', 's')
      .replaceAll('!', 'i')
      .replaceAll('0', 'o')
      .replaceAll('1', 'i')
      .replaceAll('3', 'e')
      .replaceAll('4', 'a')
      .replaceAll('5', 's')
      .replaceAll('7', 't');
}

final List<String> _foldedBlocklist =
    _weakPasswordBlocklist.map(_foldForBlocklist).toList(growable: false);

/// True if [password] is, or merely contains, one of the blocklisted
/// passwords once folded.
///
/// Substring rather than equality, deliberately. "MyPassword2024!" is not
/// meaningfully stronger than "password" against the attack this list
/// exists to stop — the guess list is seeded with exactly these strings
/// and their common extensions. Over-blocking is possible in principle
/// (a passphrase that happens to contain "iloveyou" is refused) but the
/// list is thirty entries of the most-guessed passwords in existence, so
/// the trade is worth making.
bool _isBlocklisted(String password) {
  final folded = _foldForBlocklist(password);
  if (folded.isEmpty) return false;
  return _foldedBlocklist.any(folded.contains);
}

/// Returns a user-facing reason the password is rejected, or null if it
/// passes every rule.
///
/// The blocklist is checked BEFORE the character-class rules, and the
/// order matters. Every entry on the list is lowercase letters and digits,
/// so each one fails the uppercase rule first — which meant the blocklist
/// branch could never execute, and the user was told to add a capital
/// letter rather than that their password is one of the most guessed in
/// existence. Doing what that message asks produced an accepted password.
String? validatePassword(String password) {
  if (password.length < kMinPasswordLength) {
    return "Password must be at least $kMinPasswordLength characters.";
  }
  if (password.length > kMaxPasswordLength) {
    return "Password must be $kMaxPasswordLength characters or fewer.";
  }
  if (_isBlocklisted(password)) {
    return "That password is far too common — please choose something less guessable.";
  }
  if (!RegExp(r'[A-Z]').hasMatch(password)) {
    return "Password must include at least one uppercase letter.";
  }
  if (!RegExp(r'[a-z]').hasMatch(password)) {
    return "Password must include at least one lowercase letter.";
  }
  if (!RegExp(r'[0-9]').hasMatch(password)) {
    return "Password must include at least one number.";
  }
  if (!RegExp(r'[!@#$%^&*(),.?":{}|<>_\-+=\[\]~`;/\\]').hasMatch(password)) {
    return "Password must include at least one symbol (e.g. !@#\$%).";
  }
  return null;
}

enum PasswordStrength { veryWeak, weak, fair, strong, veryStrong }

/// A rough 0-4 strength score for the visual meter — NOT the same thing as
/// validatePassword's pass/fail rule check above (a password can score
/// "fair" here while still failing a hard requirement, e.g. missing a
/// symbol) — this is meant to encourage going beyond the bare minimum,
/// not to replace the hard rules.
PasswordStrength scorePasswordStrength(String password) {
  if (password.isEmpty) return PasswordStrength.veryWeak;
  if (_isBlocklisted(password)) {
    return PasswordStrength.veryWeak;
  }

  var score = 0;
  if (password.length >= kMinPasswordLength) score++;
  if (password.length >= 12) score++;
  if (RegExp(r'[A-Z]').hasMatch(password) && RegExp(r'[a-z]').hasMatch(password)) score++;
  if (RegExp(r'[0-9]').hasMatch(password)) score++;
  if (RegExp(r'[!@#$%^&*(),.?":{}|<>_\-+=\[\]~`;/\\]').hasMatch(password)) score++;

  switch (score) {
    case 0:
    case 1:
      return PasswordStrength.veryWeak;
    case 2:
      return PasswordStrength.weak;
    case 3:
      return PasswordStrength.fair;
    case 4:
      return PasswordStrength.strong;
    default:
      return PasswordStrength.veryStrong;
  }
}


/// Every problem with a sign-up form, in the order the fields appear.
///
/// Collected rather than short-circuited. The form used to validate with a
/// bail-on-first chain, so somebody who got all four wrong fixed one,
/// pressed Join, and was told about the next — four round trips to learn
/// four things the form already knew on the first press.
///
/// A named function rather than a block inside the submit handler so the
/// two judgement calls below are testable, and visible to whoever changes
/// them next.
List<String> collectSignUpErrors({
  required String username,
  required String email,
  required String password,
  required String confirmPassword,
}) {
  final errors = <String>[];

  final usernameError = validateUsername(username);
  if (usernameError != null) errors.add(usernameError);

  // validateAccountEmail, not validateEmail: the institutional domain and
  // student-number rules apply to an address BECOMING an account. See that
  // function's note on why password reset must stay generic.
  final emailError = validateAccountEmail(email);
  if (emailError != null) errors.add(emailError);

  final passwordError = validatePassword(password);
  if (passwordError != null) errors.add(passwordError);

  // Only worth saying once the password itself is acceptable. Telling
  // somebody their password is too short AND that it does not match the
  // confirmation is two complaints about one field they are part-way
  // through typing — the mismatch is noise until the first is fixed.
  if (passwordError == null && password != confirmPassword) {
    errors.add("Passwords don't match.");
  }

  return errors;
}
