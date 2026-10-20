package body Stabbypossum_Groups.Federation_Helpers
  with SPARK_Mode
is
   function Decide_Embedded_Group_Content
     (Envelope              : Embedded_Envelope_Kind;
      Announcer_Is_Group    : Boolean;
      Announcer_Is_Followed : Boolean;
      Content_Type_OK       : Boolean;
      Content_ID_OK         : Boolean;
      Same_Host_As_Group    : Boolean) return Embedded_Decision
   is
   begin
      if Envelope = Unsupported_Envelope
        or else not Announcer_Is_Group
        or else not Announcer_Is_Followed
        or else not Content_Type_OK
        or else not Content_ID_OK
      then
         return Not_Group_Content;
      elsif Same_Host_As_Group then
         return Take_Embedded;
      end if;
      return Fetch_From_Origin;
   end Decide_Embedded_Group_Content;

   function Include_Group_In_Reply
     (Audience_Matches      : Boolean;
      Group_Is_Addressed    : Boolean;
      Announced_By_Group    : Boolean;
      Announcer_Is_Group    : Boolean;
      Announcer_Is_Followed : Boolean) return Boolean
   is
   begin
      return Audience_Matches
        and then Group_Is_Addressed
        and then Announced_By_Group
        and then Announcer_Is_Group
        and then Announcer_Is_Followed;
   end Include_Group_In_Reply;

   function Include_Declared_Community
     (Audience_Is_Safe   : Boolean;
      Audience_Is_Group  : Boolean;
      Group_Is_Addressed : Boolean) return Boolean is
     (Audience_Is_Safe
      and then Audience_Is_Group
      and then Group_Is_Addressed);

   function Include_In_Followed_Groups
     (Follow_Is_Confirmed : Boolean;
      Cache_Is_Object     : Boolean;
      Actor_ID_Matches    : Boolean;
      Actor_Is_Group      : Boolean) return Boolean
   is
   begin
      return Follow_Is_Confirmed
        and then Cache_Is_Object
        and then Actor_ID_Matches
        and then Actor_Is_Group;
   end Include_In_Followed_Groups;
end Stabbypossum_Groups.Federation_Helpers;
