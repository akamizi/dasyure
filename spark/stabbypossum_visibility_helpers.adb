package body Stabbypossum_Visibility_Helpers
  with SPARK_Mode
is
   function Mastodon_Visibility
     (Public_In_To   : Boolean;
      Public_In_CC   : Boolean;
      Followers_In_To : Boolean) return String
   is
   begin
      if Public_In_To then
         return "public";
      elsif Public_In_CC then
         return "unlisted";
      elsif Followers_In_To then
         return "private";
      end if;

      return "direct";
   end Mastodon_Visibility;
end Stabbypossum_Visibility_Helpers;
