package Stabbypossum_Timeline_Privacy_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Base_URL_Length  : constant Natural := 2_048;
   Max_UID_Length       : constant Natural := 128;
   Max_Recipient_Length : constant Natural := 4_096;

   type Snac_Create_Update_Reason is
     (Snac_Not_For_User,
      Snac_Followed_Actor,
      Snac_Explicit_Recipient,
      Snac_Followed_Recipient,
      Snac_Followers_Collection,
      Snac_Followed_Attribution,
      Snac_Reply_To_Followed_Actor,
      Snac_Followed_Hashtag);

   function Snac_Create_Update_Delivery_Reason
     (Self_Authored             : Boolean;
      Blocked_Hashtag          : Boolean;
      Public_Message           : Boolean;
      Actor_Followed           : Boolean;
      Explicit_Recipient       : Boolean;
      Followed_Recipient       : Boolean;
      Followers_Collection     : Boolean;
      Attributed_Followed      : Boolean;
      Reply_Actor_Followed     : Boolean;
      Followed_Hashtag         : Boolean)
      return Snac_Create_Update_Reason
   with
     Global => null,
     Post =>
       (if Self_Authored or else Blocked_Hashtag then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Not_For_User
        elsif Public_Message and then Actor_Followed then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Followed_Actor
        elsif Explicit_Recipient then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Explicit_Recipient
        elsif Public_Message and then Followed_Recipient then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Followed_Recipient
        elsif (not Public_Message) and then Followers_Collection then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Followers_Collection
        elsif Public_Message and then Attributed_Followed then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Followed_Attribution
        elsif Public_Message and then Reply_Actor_Followed then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Reply_To_Followed_Actor
        elsif Public_Message and then Followed_Hashtag then
          Snac_Create_Update_Delivery_Reason'Result = Snac_Followed_Hashtag
        else
          Snac_Create_Update_Delivery_Reason'Result = Snac_Not_For_User);

   function Snac_Create_Update_Is_For_User
     (Self_Authored             : Boolean;
      Blocked_Hashtag          : Boolean;
      Public_Message           : Boolean;
      Actor_Followed           : Boolean;
      Explicit_Recipient       : Boolean;
      Followed_Recipient       : Boolean;
      Followers_Collection     : Boolean;
      Attributed_Followed      : Boolean;
      Reply_Actor_Followed     : Boolean;
      Followed_Hashtag         : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Snac_Create_Update_Is_For_User'Result =
         (Snac_Create_Update_Delivery_Reason
            (Self_Authored,
             Blocked_Hashtag,
             Public_Message,
             Actor_Followed,
             Explicit_Recipient,
             Followed_Recipient,
             Followers_Collection,
             Attributed_Followed,
             Reply_Actor_Followed,
             Followed_Hashtag) /= Snac_Not_For_User);

   function S2S_Message_Is_For_User
     (Self_Authored       : Boolean;
      Blocked_Hashtag    : Boolean;
      Public_Message     : Boolean;
      Author_Followed    : Boolean;
      Explicit_Recipient : Boolean) return Boolean
   with
     Global => null,
     Post =>
       S2S_Message_Is_For_User'Result =
         ((not Blocked_Hashtag)
          and then
            (Self_Authored
             or else Explicit_Recipient
             or else (Public_Message and then Author_Followed)));

   function Is_Local_Explicit_Recipient
     (Base_URL  : String;
      UID       : String;
      Recipient : String) return Boolean
   with
     Global => null,
     Pre =>
       Base_URL'First = 1
       and then UID'First = 1
       and then Recipient'First = 1
       and then Base_URL'Length in 1 .. Max_Base_URL_Length
       and then UID'Length in 1 .. Max_UID_Length
       and then Recipient'Length <= Max_Recipient_Length;
end Stabbypossum_Timeline_Privacy_Helpers;
