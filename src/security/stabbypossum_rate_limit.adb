with Stabbypossum_Legacy_Fields;
with Ada.Calendar;
with Ada.Strings.Unbounded;

with Stabbypossum_HTTP_Fields;
with Stabbypossum_HTTP_Messages;
with GNAT.SHA256;

with Stabbypossum_Cookie_Helpers;
with Stabbypossum_Password_Hash_Helpers;
with Stabbypossum_Rate_Limit_Helpers;
with Stabbypossum_Session_Helpers;
with Stabbypossum_String_Helpers;
with Stabbypossum_Unpredictable_Token;

package body Stabbypossum_Rate_Limit is
   use Ada.Strings.Unbounded;
   use type Ada.Calendar.Time;

   Guard_Cookie_Token_Length : constant := 32;
   Guard_Cookie_Signature_Length : constant := 64; -- SHA-256 hex digest

   -- Generated once at process elaboration (never persisted, never
   -- logged): forging a guard cookie now requires knowing this key, not
   -- just producing a hex string of the right shape. Losing it on
   -- restart is harmless -- guard cookies are short-lived and every
   -- outstanding one simply stops verifying, falling back to "no cookie"
   -- exactly as if none had been sent, which the login gate never lets
   -- through at all (see Stabbypossum_Rate_Limit_Helpers.Login_Gate_Decision).
   Guard_Cookie_Signing_Key : constant String :=
     Stabbypossum_Unpredictable_Token.Random_Hex (32);

   function Sign_Token (Token : String) return String is
      Ctx : GNAT.SHA256.Context :=
        GNAT.SHA256.HMAC_Initial_Context (Key => Guard_Cookie_Signing_Key);
   begin
      GNAT.SHA256.Update (Ctx, Token);
      return GNAT.SHA256.Digest (Ctx);
   end Sign_Token;

   Tier2_Max_Failures : constant := 5;
   Tier2_Lockout_Seconds : constant := 30;

   Cookie_Table_Capacity : constant := 1024;

   function Unix_Seconds return Long_Long_Integer is
      Epoch : constant Ada.Calendar.Time :=
        Ada.Calendar.Time_Of (1970, 1, 1, 0.0);
   begin
      return Long_Long_Integer (Ada.Calendar.Clock - Epoch);
   end Unix_Seconds;

   function Elapsed_Since (Last_Unix : Long_Long_Integer) return Natural is
      Now : constant Long_Long_Integer := Unix_Seconds;
      Elapsed : constant Long_Long_Integer :=
        (if Now > Last_Unix then Now - Last_Unix else 0);
   begin
      if Elapsed > Long_Long_Integer (Natural'Last) then
         return Natural'Last;
      end if;
      return Natural (Elapsed);
   end Elapsed_Since;

   ------------------------------------------------------------------
   -- Login-abuse guard: per-cookie-value counter. A request with no
   -- verified guard cookie has no counter to check at all -- it is
   -- never allowed to compare a password (Login_Gate_Decision), so
   -- there is no shared "no identity" budget left to exhaust.
   ------------------------------------------------------------------

   type Cookie_Slot is record
      Cookie : Unbounded_String;
      Failures : Natural := 0;
      Last_Failure_Unix : Long_Long_Integer := 0;
      In_Use : Boolean := False;
   end record;

   type Cookie_Slot_Array is array (1 .. Cookie_Table_Capacity) of Cookie_Slot;

   protected Cookie_Table is
      procedure Check (Cookie : String; Allowed : out Boolean);
      procedure Record_Failure (Cookie : String);
      procedure Record_Success (Cookie : String);
   private
      Slots : Cookie_Slot_Array;
      Next_Evict : Natural := 0;
      function Find (Cookie : String) return Natural;
   end Cookie_Table;

   protected body Cookie_Table is
      function Find (Cookie : String) return Natural is
      begin
         for I in Slots'Range loop
            if Slots (I).In_Use
              and then To_String (Slots (I).Cookie) = Cookie
            then
               return I;
            end if;
         end loop;
         return 0;
      end Find;

      procedure Check (Cookie : String; Allowed : out Boolean) is
         Index : constant Natural := Find (Cookie);
      begin
         if Index = 0 then
            Allowed := True;
            return;
         end if;

         Allowed := Stabbypossum_Rate_Limit_Helpers.Attempt_Allowed
           (Slots (Index).Failures,
            Elapsed_Since (Slots (Index).Last_Failure_Unix),
            Tier2_Max_Failures, Tier2_Lockout_Seconds);
      end Check;

      procedure Record_Failure (Cookie : String) is
         Index : Natural := Find (Cookie);
      begin
         if Index = 0 then
            for I in Slots'Range loop
               if not Slots (I).In_Use then
                  Index := I;
                  exit;
               end if;
            end loop;

            if Index = 0 then
               -- Table full: evict round-robin rather than adding
               -- eviction-policy complexity for a case that should be
               -- rare (Cookie_Table_Capacity concurrently-throttled
               -- cookies at once).
               Next_Evict := Next_Evict mod Cookie_Table_Capacity + 1;
               Index := Next_Evict;
            end if;

            Slots (Index) :=
              (Cookie => To_Unbounded_String (Cookie),
               Failures => 0,
               Last_Failure_Unix => 0,
               In_Use => True);
         end if;

         Slots (Index).Failures := Slots (Index).Failures + 1;
         Slots (Index).Last_Failure_Unix := Unix_Seconds;
      end Record_Failure;

      procedure Record_Success (Cookie : String) is
         Index : constant Natural := Find (Cookie);
      begin
         if Index /= 0 then
            Slots (Index).In_Use := False;
            Slots (Index).Cookie := Null_Unbounded_String;
         end if;
      end Record_Success;
   end Cookie_Table;

   function Cookie_Attempt_Allowed (Cookie : String) return Boolean is
      Allowed : Boolean;
   begin
      Cookie_Table.Check (Cookie, Allowed);
      return Allowed;
   end Cookie_Attempt_Allowed;

   procedure Record_Cookie_Failure (Cookie : String) is
   begin
      Cookie_Table.Record_Failure (Cookie);
   end Record_Cookie_Failure;

   procedure Record_Cookie_Success (Cookie : String) is
   begin
      Cookie_Table.Record_Success (Cookie);
   end Record_Cookie_Success;

   function Guard_Cookie_Value (Request : Stabbypossum_HTTP_Request.Data) return String is
      Header : constant String :=
        Stabbypossum_HTTP_Fields.Get_Values (Stabbypossum_HTTP_Request.Header (Request), "cookie");
      Current : constant String :=
        Stabbypossum_Cookie_Helpers.Cookie_Value (Header, Guard_Cookie_Name);
      Value : constant String :=
        (if Current /= "" then Current
         else Stabbypossum_Cookie_Helpers.Cookie_Value
           (Header, Stabbypossum_Legacy_Fields.Legacy (Guard_Cookie_Name)));
   begin
      -- "" covers three cases identically: no cookie sent, a
      -- syntactically-invalid one, and one whose signature does not
      -- verify (i.e. any value the client fabricated itself rather than
      -- one this process issued via Set_Guard_Cookie). All three fall
      -- back to the tier-1 (no-cookie) guard -- an attacker cannot mint
      -- a fresh "unknown but well-formed" cookie to escape tier-2's
      -- per-cookie failure count, because an unsigned cookie is never
      -- treated as a cookie at all.
      if not Stabbypossum_String_Helpers.Is_Hex_String (Value)
        or else Value'Length
          /= Guard_Cookie_Token_Length + Guard_Cookie_Signature_Length
      then
         return "";
      end if;

      declare
         Token : constant String :=
           Value (Value'First .. Value'First + Guard_Cookie_Token_Length - 1);
         Signature : constant String :=
           Value (Value'First + Guard_Cookie_Token_Length .. Value'Last);
      begin
         if not Stabbypossum_Password_Hash_Helpers.Constant_Time_Equal
           (Signature, Sign_Token (Token))
         then
            return "";
         end if;
         return Token;
      end;
   end Guard_Cookie_Value;

   procedure Set_Guard_Cookie
     (Response : in out Stabbypossum_HTTP_Response.Data;
      Config   : Stabbypossum_Server_Config.Server_Config)
   is
      Token : constant String :=
        Stabbypossum_Unpredictable_Token.Random_Hex (Guard_Cookie_Token_Length);
      Value : constant String := Token & Sign_Token (Token);
      Secure : constant Boolean :=
        Ada.Strings.Unbounded.To_String (Config.Protocol) = "https";
   begin
      Stabbypossum_HTTP_Response.Add_Header
        (Response,
         "Set-Cookie",
         Stabbypossum_Session_Helpers.Set_Cookie_Header
           (Guard_Cookie_Name, Value, Secure,
            Long_Long_Integer (Guard_Cookie_Max_Age_Seconds)));
   end Set_Guard_Cookie;

   function Guard_Cookie_Priming_Redirect
     (Location : String;
      Config   : Stabbypossum_Server_Config.Server_Config) return Stabbypossum_HTTP_Response.Data
   is
      Result : Stabbypossum_HTTP_Response.Data :=
        Stabbypossum_HTTP_Response.Acknowledge (Stabbypossum_HTTP_Messages.S302, "",
          "text/html; charset=utf-8");
   begin
      Stabbypossum_HTTP_Response.Set_Location (Result, Location);
      Stabbypossum_HTTP_Response.Update_Header
        (Result, "Cache-Control", "no-cache, must-revalidate, max-age=0");
      Set_Guard_Cookie (Result, Config);
      return Result;
   end Guard_Cookie_Priming_Redirect;

   procedure Add_Security_Headers
     (Response : in out Stabbypossum_HTTP_Response.Data;
      Config   : Stabbypossum_Server_Config.Server_Config)
   is
   begin
      Stabbypossum_HTTP_Response.Add_Header (Response, "X-Frame-Options", "DENY");
      if Ada.Strings.Unbounded.To_String (Config.Protocol) = "https" then
         Stabbypossum_HTTP_Response.Add_Header
           (Response, "Strict-Transport-Security", "max-age=31536000");
      end if;
   end Add_Security_Headers;

end Stabbypossum_Rate_Limit;
