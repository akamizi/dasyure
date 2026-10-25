with Ada.Strings.Unbounded;

with Stabbypossum_Groups.Port;

package Stabbypossum_Groups.Federation is
   subtype Value is Stabbypossum_Groups.Port.Value;

   type Embedded_Group_Result is
     (Embedded_Not_Applicable,
      Embedded_Rejected,
      Embedded_Validated,
      --  Group content hosted elsewhere: Canonical_ID names it, and the
      --  caller fetches it from there instead of trusting the copy.
      Embedded_Fetch_Origin,
      Embedded_Stored,
      Embedded_Store_Failed);

   --  Return cached Group actors whose outbound Follow has been accepted.
   --  This is a local storage view and never performs network discovery.
   function Followed_Groups
     (Port : Stabbypossum_Groups.Port.Instance'Class) return Value;

   --  Validate an Announce transport envelope using only the already-fetched
   --  Group actor and the confirmed local following relation. No network or
   --  storage mutation is performed.
   function Is_Validated_Transport
     (Port         : Stabbypossum_Groups.Port.Instance'Class;
      Announcer    : String;
      Group_Object : Value;
      Envelope     : Value) return Boolean;

   --  Decide what an object embedded in an Announce from a followed Group
   --  is: content to take as it came, content to fetch from where it
   --  lives, or not group content at all.  No content is persisted here: timeline policy and storage remain owned
   --  by the queue orchestrator.
   procedure Resolve_Embedded_Announce
     (Port         : Stabbypossum_Groups.Port.Instance'Class;
      Announcer    : String;
      Envelope     : Value;
      Content      : out Value;
      Canonical_ID : out Ada.Strings.Unbounded.Unbounded_String;
      Result       : out Embedded_Group_Result);

   --  Return the Group that must receive a reply to Parent: the followed
   --  Group that announced it, the community it declares as audience, or a
   --  followed Group it is addressed to; the empty string when none.
   function Reply_Audience
     (Port   : Stabbypossum_Groups.Port.Instance'Class;
      Parent : Value) return String;
   --  The community a message belongs to: the Group that relayed it, or
   --  the Group its audience names; the empty string when it is nobody's.
   --  Only what is already stored is read -- a community the server has
   --  never seen is not one it can sort by.
   function Community_Of
     (Port      : Stabbypossum_Groups.Port.Instance'Class;
      Object    : Value;
      Announcer : String := "") return String;

   --  For the web UI's "via": the Groups the reader follows that a
   --  message is in -- its announcer, its audience, those it is addressed
   --  to or mentions -- in that order, without repeats nor its author, at
   --  most three (two are shown, a third only adds "...").  An array of
   --  actor ids, none without a reader.  Only_Relayed keeps the announcer alone: a message that
   --  is not public is in a community only if the community relayed it,
   --  naming one is no proof (Lemmy refuses what is not public).
   function Communities_Of
     (Port         : Stabbypossum_Groups.Port.Instance'Class;
      Object       : Value;
      Announcer    : String := "";
      Only_Relayed : Boolean := False) return Value;

   --  A community relays every vote, edit and deletion made in it, the
   --  activity embedded in an Announce.  That is no post: its id names
   --  nothing to fetch and show.
   function Is_Relayed_Activity (Type_Name : String) return Boolean is
     (Type_Name in "Delete" | "Update" | "Undo" | "Like" | "Dislike"
        | "EmojiReact" | "Add" | "Remove" | "Lock" | "Flag" | "Follow"
        | "Accept" | "Reject" | "Block" | "Announce");
end Stabbypossum_Groups.Federation;
