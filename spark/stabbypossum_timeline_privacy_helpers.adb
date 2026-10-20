package body Stabbypossum_Timeline_Privacy_Helpers
  with SPARK_Mode
is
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
   is
   begin
      if Self_Authored or else Blocked_Hashtag then
         return Snac_Not_For_User;
      elsif Public_Message and then Actor_Followed then
         return Snac_Followed_Actor;
      elsif Explicit_Recipient then
         return Snac_Explicit_Recipient;
      elsif Public_Message and then Followed_Recipient then
         return Snac_Followed_Recipient;
      elsif (not Public_Message) and then Followers_Collection then
         return Snac_Followers_Collection;
      elsif Public_Message and then Attributed_Followed then
         return Snac_Followed_Attribution;
      elsif Public_Message and then Reply_Actor_Followed then
         return Snac_Reply_To_Followed_Actor;
      elsif Public_Message and then Followed_Hashtag then
         return Snac_Followed_Hashtag;
      else
         return Snac_Not_For_User;
      end if;
   end Snac_Create_Update_Delivery_Reason;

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
   is
   begin
      return Snac_Create_Update_Delivery_Reason
        (Self_Authored,
         Blocked_Hashtag,
         Public_Message,
         Actor_Followed,
         Explicit_Recipient,
         Followed_Recipient,
         Followers_Collection,
         Attributed_Followed,
         Reply_Actor_Followed,
         Followed_Hashtag) /= Snac_Not_For_User;
   end Snac_Create_Update_Is_For_User;

   function S2S_Message_Is_For_User
     (Self_Authored       : Boolean;
      Blocked_Hashtag    : Boolean;
      Public_Message     : Boolean;
      Author_Followed    : Boolean;
      Explicit_Recipient : Boolean) return Boolean
   is
   begin
      if Blocked_Hashtag then
         return False;
      end if;

      return Self_Authored
        or else Explicit_Recipient
        or else (Public_Message and then Author_Followed);
   end S2S_Message_Is_For_User;

   function Has_Local_Actor_Prefix
     (Base_URL  : String;
      UID       : String;
      Recipient : String;
      Alt_Path  : Boolean) return Boolean
   with
     Pre =>
       Base_URL'First = 1
       and then UID'First = 1
       and then Recipient'First = 1
       and then Base_URL'Length in 1 .. Max_Base_URL_Length
       and then UID'Length in 1 .. Max_UID_Length
       and then Recipient'Length <= Max_Recipient_Length
   is
      Sep_Len : constant Natural := (if Alt_Path then 7 else 1);
      Prefix_Last : constant Natural :=
        Recipient'First + Base_URL'Length + Sep_Len - 1;
      UID_First : constant Natural := Prefix_Last + 1;
      UID_Last  : constant Natural := UID_First + UID'Length - 1;
      Followers_First : constant Natural := UID_Last + 1;
      Followers_Len : constant Natural := 10;
      Followers_Last : constant Natural := Followers_First + Followers_Len - 1;
      Exact_Len : constant Natural := Base_URL'Length + Sep_Len + UID'Length;
      Followers_Total_Len : constant Natural := Exact_Len + Followers_Len;
   begin
      if Recipient'Length /= Exact_Len
        and then Recipient'Length /= Followers_Total_Len
      then
         return False;
      end if;

      if Recipient (Recipient'First .. Recipient'First + Base_URL'Length - 1)
        /= Base_URL
      then
         return False;
      end if;

      if Alt_Path then
         if Recipient (Recipient'First + Base_URL'Length .. Prefix_Last)
           /= "/users/"
         then
            return False;
         end if;
      elsif Recipient (Recipient'First + Base_URL'Length) /= '/' then
         return False;
      end if;

      if Recipient (UID_First .. UID_Last) /= UID then
         return False;
      end if;

      return Recipient'Length = Exact_Len
        or else Recipient (Followers_First .. Followers_Last) = "/followers";
   end Has_Local_Actor_Prefix;

   function Is_Local_Explicit_Recipient
     (Base_URL  : String;
      UID       : String;
      Recipient : String) return Boolean
   is
   begin
      return Has_Local_Actor_Prefix (Base_URL, UID, Recipient, False)
        or else Has_Local_Actor_Prefix (Base_URL, UID, Recipient, True);
   end Is_Local_Explicit_Recipient;
end Stabbypossum_Timeline_Privacy_Helpers;
