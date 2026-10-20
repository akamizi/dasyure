private package Stabbypossum_Groups.Federation_Helpers
  with SPARK_Mode
is
   pragma Pure;

   type Embedded_Envelope_Kind is
     (Unsupported_Envelope,
      Create_Envelope,
      Direct_Object_Envelope);

   --  What a followed Group's Announce of embedded content is.  The form
   --  is not judged -- the servers that host groups do not agree on
   --  audience, addressing or attribution -- only who answers for it.
   --  The Group's own server answers for what lives on it, so that is
   --  taken as embedded; anything hosted elsewhere is fetched from where
   --  it lives, or a Group could put words in anyone's mouth.
   type Embedded_Decision is
     (Not_Group_Content,
      Take_Embedded,
      Fetch_From_Origin);

   function Decide_Embedded_Group_Content
     (Envelope              : Embedded_Envelope_Kind;
      Announcer_Is_Group    : Boolean;
      Announcer_Is_Followed : Boolean;
      Content_Type_OK       : Boolean;
      Content_ID_OK         : Boolean;
      Same_Host_As_Group    : Boolean) return Embedded_Decision
   with
     Global => null,
     Post =>
       Decide_Embedded_Group_Content'Result =
         (if Envelope = Unsupported_Envelope
            or else not Announcer_Is_Group
            or else not Announcer_Is_Followed
            or else not Content_Type_OK
            or else not Content_ID_OK
          then Not_Group_Content
          elsif Same_Host_As_Group then Take_Embedded
          else Fetch_From_Origin);

   function Include_Group_In_Reply
     (Audience_Matches      : Boolean;
      Group_Is_Addressed    : Boolean;
      Announced_By_Group    : Boolean;
      Announcer_Is_Group    : Boolean;
      Announcer_Is_Followed : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Include_Group_In_Reply'Result =
         (Audience_Matches
          and then Group_Is_Addressed
          and then Announced_By_Group
          and then Announcer_Is_Group
          and then Announcer_Is_Followed);

   --  A reply goes to the community its parent declares, followed or not,
   --  when that audience is a safe Group id the parent is addressed to.
   function Include_Declared_Community
     (Audience_Is_Safe   : Boolean;
      Audience_Is_Group  : Boolean;
      Group_Is_Addressed : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Include_Declared_Community'Result =
         (Audience_Is_Safe
          and then Audience_Is_Group
          and then Group_Is_Addressed);

   function Include_In_Followed_Groups
     (Follow_Is_Confirmed : Boolean;
      Cache_Is_Object     : Boolean;
      Actor_ID_Matches    : Boolean;
      Actor_Is_Group      : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Include_In_Followed_Groups'Result =
         (Follow_Is_Confirmed
          and then Cache_Is_Object
          and then Actor_ID_Matches
          and then Actor_Is_Group);
end Stabbypossum_Groups.Federation_Helpers;
