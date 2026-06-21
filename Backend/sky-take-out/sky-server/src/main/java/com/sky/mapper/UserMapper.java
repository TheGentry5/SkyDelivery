package com.sky.mapper;

import org.apache.ibatis.annotations.Mapper;
import org.apache.ibatis.annotations.Select;

import com.sky.entity.User;

@Mapper
public interface UserMapper {

    /**
     * 根据openid查询用户信息
     * @param openid
     * @return
     */
    @Select("SELECT * FROM user WHERE openid = #{openid}")
    User getByOpenid(String openid);

    /**
     * 插入用户信息
     * @param user
     */
    void insert(User user);

    /**
     * 插入数据
     * @param userId
     * @return
     */
    @Select("SELECT * FROM user WHERE id = #{id}")
    User getById(Long userId);
}
