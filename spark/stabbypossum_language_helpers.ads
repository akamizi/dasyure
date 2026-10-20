package Stabbypossum_Language_Helpers
  with SPARK_Mode
is
   pragma Pure;

   function Language_Code
     (Explicit_Language : String;
      Default_Languages : String) return String
     with
       Global => null,
       Post => Language_Code'Result'Length in 0 | 2;

   type Outbound_Language_Action is
     (Omit_Language,
      Use_Author_Language,
      Inherit_Parent_Language);

   function Select_Outbound_Language
     (Is_Group_Reply        : Boolean;
      Parent_Has_Language   : Boolean;
      Author_Has_Language   : Boolean) return Outbound_Language_Action
   is
     (if Is_Group_Reply then
         (if Parent_Has_Language
          then Inherit_Parent_Language
          else Omit_Language)
      elsif Author_Has_Language then Use_Author_Language
      else Omit_Language)
   with
     Global => null,
     Post =>
       (if Is_Group_Reply then
           (if Parent_Has_Language
            then Select_Outbound_Language'Result = Inherit_Parent_Language
            else Select_Outbound_Language'Result = Omit_Language)
        elsif Author_Has_Language then
           Select_Outbound_Language'Result = Use_Author_Language
        else Select_Outbound_Language'Result = Omit_Language);
end Stabbypossum_Language_Helpers;
