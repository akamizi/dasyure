--  Focused regression test for
--  Dasyure_OAuth_Helpers.Authorization_Code_Valid.
--
--  This is a standalone driver (not wired into any .gpr Main) so it can be
--  compiled and run in isolation against just the units it depends on:
--
--    gnatmake -I spark spark/dasyure_oauth_helpers_selftest.adb \
--      -o /tmp/oauth_helpers_selftest
--    /tmp/oauth_helpers_selftest
--
--  It guards against a fixed timing-attack vulnerability: the stored
--  authorization code (and, at the same time, the OAuth client_secret at
--  its two call sites in src/http/dasyure_oauth.adb, which this SPARK
--  unit cannot reach directly) used to be compared with a short-circuiting
--  plain "=" ("Stored_Code = Submitted_Code"), which returns as soon as it
--  finds the first mismatched byte. That leaks a per-byte timing signal an
--  attacker can use to guess a valid code one character at a time.
--  Authorization_Code_Valid now routes matching-length comparisons through
--  Dasyure_Password_Hash_Helpers.Constant_Time_Equal, the same helper
--  already used (and SPARK-proved equivalent to plain "=", so functional
--  behavior is unchanged) for the login password and the guard-cookie
--  signature checks.
--
--  This test cannot measure timing (inherently flaky in CI); instead it
--  pins the exact functional truth table Authorization_Code_Valid's
--  postcondition already states -- including the same-length-but-wrong
--  case that is the entire point of the fix, and the over-length inputs
--  that Constant_Time_Equal's own precondition cannot accept (both stored
--  and submitted codes here are attacker-influenced request data, unlike
--  an internally-generated hash, so this path is reachable) -- so a
--  regression back to a bare "=" or a precondition violation on a long
--  submitted code would each be caught here even though both would
--  otherwise be functionally invisible to a black-box HTTP smoke test.

with Ada.Text_IO;
with Ada.Command_Line;

with Dasyure_OAuth_Helpers;
with Dasyure_Password_Hash_Helpers;

procedure Dasyure_OAuth_Helpers_Selftest is
   Failures : Natural := 0;

   procedure Check (Description : String; Passed : Boolean) is
   begin
      if Passed then
         Ada.Text_IO.Put_Line ("ok - " & Description);
      else
         Ada.Text_IO.Put_Line ("FAIL - " & Description);
         Failures := Failures + 1;
      end if;
   end Check;

   procedure Check_Authorization_Code_Valid
     (Description                 : String;
      Stored_Code, Submitted_Code : String;
      Expected                    : Boolean)
   is
      Actual : constant Boolean :=
        Dasyure_OAuth_Helpers.Authorization_Code_Valid
          (Stored_Code, Submitted_Code);
   begin
      Check
        ("Authorization_Code_Valid: " & Description & " = "
         & Boolean'Image (Expected),
         Actual = Expected);
   end Check_Authorization_Code_Valid;

   Real_Code : constant String := "d41d8cd98f00b204e9800998ecf8427e";
   --  Same length as Real_Code, differing only in the last byte -- the
   --  exact shape a short-circuiting "=" and a constant-time compare must
   --  agree on (both reject it), but which a byte-at-a-time timing probe
   --  would otherwise be able to distinguish from a total mismatch.
   Same_Length_Wrong_Code : constant String :=
     "d41d8cd98f00b204e9800998ecf8427f";

   Over_Length : constant Natural :=
     Dasyure_Password_Hash_Helpers.Max_Part_Length + 1;
   Long_A : constant String (1 .. Over_Length) := (others => 'a');
   Long_B : constant String (1 .. Over_Length) := (others => 'a');
   Long_C : constant String (1 .. Over_Length) :=
     Long_A (1 .. Over_Length - 1) & 'b';
   use Dasyure_OAuth_Helpers;
begin
   Check ("a scope of the list", Has_Scope ("read write", "write"));
   Check ("not part of a name", not Has_Scope ("read:blocks", "read"));
   Check ("nothing from nothing", not Has_Scope ("", "read"));

   Check ("narrowed to the app", Narrow_Scopes ("read write", "read") = "read");
   Check ("within a wider one",
          Narrow_Scopes ("write:media", "read write") = "write:media");
   Check ("nothing asked, all of it",
          Narrow_Scopes ("", "read write") = "read write");
   Check ("nothing in common", Narrow_Scopes ("push", "read") = "");

   Check ("read reads",
          Scope_Permits ("read", True, "/api/v1/timelines/home"));
   Check ("read does not write",
          not Scope_Permits ("read", False, "/api/v1/statuses"));
   Check ("write writes",
          Scope_Permits ("write", False, "/api/v1/statuses"));
   Check ("write does not read",
          not Scope_Permits ("write", True, "/api/v1/timelines/home"));
   Check ("an area of write",
          Scope_Permits ("write:media", False, "/api/v2/media"));
   Check ("only that area",
          not Scope_Permits ("write:media", False, "/api/v1/statuses"));
   Check ("an area of read",
          not Scope_Permits ("read:accounts", True, "/api/v1/timelines/home"));
   Check ("follow follows",
          Scope_Permits ("follow", False, "/api/v1/accounts/1/follow"));
   Check ("follow does not post",
          not Scope_Permits ("follow", False, "/api/v1/statuses"));
   Check ("profile is the own account",
          Scope_Permits
            ("profile", True, "/api/v1/accounts/verify_credentials"));
   Check ("profile is nothing else",
          not Scope_Permits ("profile", True, "/api/v1/notifications"));
   Check ("push is its own",
          Scope_Permits ("push", False, "/api/v1/push/subscription")
          and then
            not Scope_Permits ("write", False, "/api/v1/push/subscription"));
   Check ("the instance is anybody's",
          Scope_Permits ("write", True, "/api/v1/instance"));

   Check ("client_credentials needs no code",
          OAuth_Token_Arguments_OK ("client_credentials", "", "c", "s", "r"));
   Check ("authorization_code needs one",
          not OAuth_Token_Arguments_OK
            ("authorization_code", "", "c", "s", "r"));
   Check ("no other grant",
          not OAuth_Token_Arguments_OK ("password", "x", "c", "s", "r"));

   Check_Authorization_Code_Valid
     ("matching code", Real_Code, Real_Code, True);
   Check_Authorization_Code_Valid
     ("empty stored code", "", Real_Code, False);
   Check_Authorization_Code_Valid
     ("empty stored code, empty submitted code", "", "", False);
   Check_Authorization_Code_Valid
     ("same-length wrong code",
      Real_Code, Same_Length_Wrong_Code, False);
   Check_Authorization_Code_Valid
     ("different-length wrong code",
      Real_Code, Real_Code & "x", False);
   Check_Authorization_Code_Valid
     ("truncated code", Real_Code, Real_Code (Real_Code'First .. Real_Code'Last - 1), False);

   --  Over Constant_Time_Equal's Max_Part_Length precondition bound: must
   --  neither raise (a submitted code this long is fully attacker-
   --  controlled request data, not an internal invariant) nor silently
   --  misreport the match.
   Check_Authorization_Code_Valid
     ("over-length matching code", Long_A, Long_B, True);
   Check_Authorization_Code_Valid
     ("over-length wrong code", Long_A, Long_C, False);

   if Failures = 0 then
      Ada.Text_IO.Put_Line ("oauth-helpers-selftest: all checks passed");
   else
      Ada.Text_IO.Put_Line
        ("oauth-helpers-selftest: "
         & Natural'Image (Failures) & " check(s) failed");
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Dasyure_OAuth_Helpers_Selftest;
