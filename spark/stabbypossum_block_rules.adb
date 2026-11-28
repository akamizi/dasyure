package body Stabbypossum_Block_Rules
  with SPARK_Mode
is
   function Check_Block_Form
     (Type_Name       : String;
      Actor           : String;
      Key_Owner       : String;
      Object_Is_Local : Boolean;
      Id_Host         : String;
      Actor_Host      : String) return Block_Form is
   begin
      if Type_Name /= "Block" then
         return Form_Not_A_Block;
      elsif Actor = "" or else Actor /= Key_Owner then
         return Form_Actor_Not_Signer;
      elsif not Object_Is_Local then
         return Form_Object_Not_Local;
      elsif Actor_Host = "" or else Id_Host /= Actor_Host then
         return Form_Id_Off_Host;
      end if;
      return Form_Accepted;
   end Check_Block_Form;

   function Replaces
     (Old_Present     : Boolean;
      Old_Resurrected : Boolean;
      Old_Is_Block    : Boolean;
      New_Is_Block    : Boolean) return Boolean is
   begin
      return not Old_Present
        or else Old_Resurrected
        or else (New_Is_Block and then not Old_Is_Block);
   end Replaces;

   function Next_Step
     (Form       : Block_Form;
      Has_Target : Boolean;
      Is_Ban     : Boolean;
      Already    : Boolean) return Block_Step is
   begin
      if Form /= Form_Accepted then
         return Refuse;
      elsif Is_Ban then
         return Leave_Community;
      elsif Has_Target then
         return Refuse;
      elsif Already then
         return Keep;
      end if;
      return Record_Block;
   end Next_Step;

   function Is_Community_Ban
     (Has_Target      : Boolean;
      Known_Community : Boolean;
      Actor           : String;
      Community       : String) return Boolean is
     (Has_Target and then Known_Community
      and then Actor /= "" and then Actor = Community);

   function Is_Announced_Ban
     (Is_Block_Inside : Boolean;
      Signer          : String;
      Announcer       : String;
      Target          : String) return Boolean is
     (Is_Block_Inside and then Signer /= ""
      and then Signer = Announcer and then Target = Announcer);

   function Notify_Attempt
     (Step   : Block_Step;
      Form   : Block_Form;
      Signed : Boolean) return Boolean is
     (Step = Refuse and then Signed
      and then Form in Form_Actor_Not_Signer | Form_Id_Off_Host);

   function Purge_Holds
     (Instance_Row : Boolean;
      Admin_Row    : Boolean;
      Own_Row      : Boolean;
      Has_Reader   : Boolean) return Boolean is
     (Instance_Row or else Admin_Row or else (Has_Reader and then Own_Row));

   function Marked_For_Reader
     (Author_Blocked  : Boolean;
      Booster_Blocked : Boolean) return Boolean is
     (Author_Blocked or else Booster_Blocked);
end Stabbypossum_Block_Rules;
