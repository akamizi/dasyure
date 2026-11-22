with Ada.Calendar;
with Ada.Strings.Unbounded;

--  The name of one copy in a timeline Maildir says what the copy is:
--
--    <arrival>_<posted>_<entry md5>_<object md5>_<kind>_<version>[_<search>].json
--
--  arrival is the entry key, when the entry came into the timeline; posted
--  is the post's created_at as YYYYMMDDTHHMMSSZ, or 0 when it has none;
--  kind is "status" or "notification-<type>"; version is the mutation key
--  of this copy.  search, for a status, says whether its author let it
--  be found (FEP-5feb, FEP-268d): "i" when it may be, "n" when it may
--  not; a name without it, written before, says nothing.  Order, counts,
--  lookups, the purge and the search read names only.
package Stabbypossum_Maildir_Names is

   subtype Text is Ada.Strings.Unbounded.Unbounded_String;

   --  The search field: absent, may be found, may not.
   No_Search  : constant Character := ' ';
   Searchable : constant Character := 'i';
   Unsearchable : constant Character := 'n';

   type Copy_Name is record
      Arrival    : Text;
      Posted     : Text;
      Entry_MD5  : Text;
      Object_MD5 : Text;
      Kind       : Text;
      Version    : Text;
      Search     : Character := No_Search;
      Valid      : Boolean := False;
   end record;

   function MD5 (Identity : String) return String;

   --  created_at (ISO 8601, UTC) as the posted field; "0" when it is not
   --  one.
   function Posted_Field (Created_At : String) return String;

   --  The kind field of a status or of a notification of Notification_Type.
   function Kind_Field
     (Is_Notification   : Boolean;
      Notification_Type : String) return String;

   function Make
     (Arrival, Posted, Entry_MD5, Object_MD5, Kind, Version : String;
      Search : Character := No_Search)
      return Copy_Name;

   function Image (Name : Copy_Name) return String
   with Pre => Name.Valid;

   --  Valid is False for a name that is not a copy's.
   function Parse (File_Name : String) return Copy_Name;

   --  The earlier of posted and arrival; Known is False when neither reads.
   --  A posted 19700101T000000Z (no date in the post) counts as none.
   function Reference_Time
     (Name  : Copy_Name;
      Known : out Boolean) return Ada.Calendar.Time;

end Stabbypossum_Maildir_Names;
