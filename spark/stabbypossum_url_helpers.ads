with Stabbypossum_String_Helpers;

package Stabbypossum_URL_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_URL_Length              : constant Natural := 8_192;
   Max_Account_Resource_Length : constant Natural := 512;

   function Find_First_Char (S : String; Target : Character) return Natural
     with
       Global => null,
       Post =>
         (if Find_First_Char'Result /= 0 then
            Find_First_Char'Result in S'Range
            and then S (Find_First_Char'Result) = Target
            and then
              (for all Seen in S'First .. Find_First_Char'Result - 1 =>
                 S (Seen) /= Target)
          else
            (for all Seen in S'Range => S (Seen) /= Target));

   function Find_Scheme_Separator (URL : String) return Natural
     with
       Global => null,
       Post =>
         (if Find_Scheme_Separator'Result /= 0 then
            Find_Scheme_Separator'Result in URL'Range
            and then Find_Scheme_Separator'Result + 2 <= URL'Last
            and then URL (Find_Scheme_Separator'Result) = ':'
            and then URL (Find_Scheme_Separator'Result + 1) = '/'
            and then URL (Find_Scheme_Separator'Result + 2) = '/');

   function Strip_Scheme (URL : String) return String
     with
       Global => null,
       Pre => URL'First = 1 and then URL'Length <= Max_URL_Length,
       Post =>
         (if Stabbypossum_String_Helpers.Starts_With (URL, "http://") then
            Strip_Scheme'Result = URL (URL'First + 7 .. URL'Last)
          elsif Stabbypossum_String_Helpers.Starts_With (URL, "https://") then
            Strip_Scheme'Result = URL (URL'First + 8 .. URL'Last)
          else
            Strip_Scheme'Result = URL)
         and then Strip_Scheme'Result'Last = URL'Last;

   function Method_Lower (Method : String) return String
     with
       Global => null,
       Post =>
         Method_Lower'Result = (if Method = "POST" then "post" else "get");

   function Host_Part (URL : String) return String
     with
       Global => null,
       Pre => URL'First = 1 and then URL'Length <= Max_URL_Length;

   function Target_Part (URL : String) return String
     with
       Global => null,
       Pre => URL'First = 1 and then URL'Length <= Max_URL_Length;

   function URL_Base (URL : String) return String
     with
       Global => null,
       Pre  => URL'First = 1 and then URL'Length <= Max_URL_Length,
       Post =>
         URL_Base'Result'First = URL'First
         and then URL_Base'Result'Length <= URL'Length;

   function Absolute_Endpoint (Target, Endpoint : String) return String
     with
       Global => null,
       Pre =>
         Target'First = 1
         and then Target'Length <= Max_URL_Length
         and then Endpoint'Length <= Max_URL_Length,
       Post =>
         (if Stabbypossum_String_Helpers.Starts_With (Endpoint, "https://")
             or else Stabbypossum_String_Helpers.Starts_With (Endpoint, "http://")
          then
            Absolute_Endpoint'Result = Endpoint);

   -- Converts only a site-relative URL (one beginning with '/') into an
   -- absolute URL rooted at Target.  Absolute URLs and non-URL text are
   -- returned unchanged.  This is the canonical boundary used by custom
   -- emoji catalogs, whose values may be either image paths or legacy
   -- plain-text replacements.
   function Site_Relative_Resolution_Input_Accepted
     (Target, Value : String) return Boolean
     with
       Global => null,
       Post =>
         Site_Relative_Resolution_Input_Accepted'Result =
           (Target'First = 1
            and then Target'Length <= Max_URL_Length
            and then Value'Length <= Max_URL_Length);

   function Resolve_Site_Relative_URL (Target, Value : String) return String
     with
       Global => null,
       Pre =>
         Target'First = 1
         and then Target'Length <= Max_URL_Length
         and then Value'Length <= Max_URL_Length,
       Post =>
         (if not Stabbypossum_String_Helpers.Starts_With (Value, "/")
          then Resolve_Site_Relative_URL'Result = Value);

   function Hostname_From_URL (URL : String) return String
     with
       Global => null,
       Pre => URL'First = 1 and then URL'Length <= Max_URL_Length;

   -- Strips a trailing ":port" from an authority string (the value
   -- returned by Host_Part/Hostname_From_URL). Handles a bracketed IPv6
   -- literal ("[::1]:8080" -> "::1") and a plain "host:port" ("host:8080"
   -- -> "host"). Only strips the suffix after the last ':' when it is
   -- entirely digits, so a bare (non-bracketed, non-spec-compliant) IPv6
   -- literal is returned unchanged rather than mis-split.
   function Strip_Port (Authority : String) return String
     with
       Global => null,
       Pre  => Authority'Length <= Max_URL_Length,
       Post => Strip_Port'Result'Length <= Authority'Length;

   -- Canonicalizes a bare hostname (already extracted by Hostname_From_URL
   -- or Host_Part) for use as a block-list/allow-list key: strips a
   -- trailing port, strips one trailing '.' (DNS root-domain notation),
   -- and lowercases ASCII letters. Without this, "EVIL.example",
   -- "evil.example." and "evil.example:443" are all the same DNS name to
   -- every real resolver but three different, unrelated keys to a naive
   -- lookup -- an admin block of one leaves the others reachable.
   function Normalize_Host (Host : String) return String
     with
       Global => null,
       Pre  => Host'Length <= Max_URL_Length,
       Post => Normalize_Host'Result'Length <= Host'Length;

   function Strip_Account_Query (Query : String) return String
     with
       Global => null,
       Pre => Query'First = 1 and then Query'Length <= Max_URL_Length,
       Post => Strip_Account_Query'Result'Length <= Query'Length;

   function Last_URL_Component (URL : String) return String
     with
       Global => null,
       Pre  => URL'First = 1 and then URL'Length <= Max_URL_Length,
       Post =>
         Last_URL_Component'Result'Length <= URL'Length
         and then
           (for all Ch of Last_URL_Component'Result => Ch /= '/');

   function Strip_Key_Fragment (Key_ID : String) return String
     with
       Global => null,
       Pre => Key_ID'First = 1 and then Key_ID'Length <= Max_URL_Length,
       Post => Strip_Key_Fragment'Result'Length <= Key_ID'Length;

   function Account_Split_Valid (Resource : String) return Boolean
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length in 1 .. Max_Account_Resource_Length;

   function Account_Split_UID (Resource : String) return String
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length in 1 .. Max_Account_Resource_Length
         and then Account_Split_Valid (Resource);

   function Account_Split_Host (Resource : String) return String
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length in 1 .. Max_Account_Resource_Length
         and then Account_Split_Valid (Resource);

   function Resource_Is_URL_Form (Resource : String) return Boolean
     with
       Global => null,
       Post =>
         Resource_Is_URL_Form'Result =
           (Stabbypossum_String_Helpers.Starts_With (Resource, "https://")
            or else Stabbypossum_String_Helpers.Starts_With (Resource, "http://"));

   function Resource_URL_Valid (Resource : String) return Boolean
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length <= Max_URL_Length
         and then Resource_Is_URL_Form (Resource);

   function Resource_URL_UID (Resource : String) return String
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length <= Max_URL_Length
         and then Resource_Is_URL_Form (Resource)
         and then Resource_URL_Valid (Resource);

   function Resource_URL_Host (Resource : String) return String
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length <= Max_URL_Length
         and then Resource_Is_URL_Form (Resource)
         and then Resource_URL_Valid (Resource);

end Stabbypossum_URL_Helpers;
